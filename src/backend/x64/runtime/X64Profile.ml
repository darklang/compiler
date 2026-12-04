(* X64Profile.ml - Generate the runtime of a profiled x64 executable (--profile). *)

(* A profiled executable writes the file `dark profile` writes: a "run" line,
   then a "slice" line each time a fn that reads stdin is called, and one at
   exit. Each compiled fn counts its calls and inclusive time on entry and
   exit; the clock is the time-stamp counter less the time spent blocked in
   read(0) and writing slices, converted to ns against CLOCK_MONOTONIC when a
   slice is written. Allocation is the bytes the heap handed out. Nothing here
   is emitted unless the program is built with --profile.

   The profile area is a separate NORESERVE mapping. Its address is kept in the
   word just past the heap's end, which start-up moves down by eight bytes, so
   any code reaches it through R15 without a reserved register:

   [header][path][scratch][output buffer][counters][previous counters][shadow stack]

   Counters and previous counters hold [calls; ticks; allocated] per fn. The
   shadow stack holds [fn; start clock; allocated at start] per open call. *)

open X64Operands
module X = X86_64

type fnKind = Package | Builtin | Lambda
type fnInfo = { name : string; kind : fnKind }

let sspOff = 0
let ssEndOff = 8
let waitedOff = 16
let waitStartOff = 24
let allocOff = 32
let tsc0Off = 40
let mono0Off = 48
let lastClockOff = 56
let lastAllocOff = 64
let indexOff = 72
let fdOff = 80
let inputOff = 88
let outLenOff = 96
let numOff = 104
let denOff = 112
let pathLenOff = 120
let doneOff = 128
let sliceTicksOff = 136
let sliceAllocOff = 144
let inputStartOff = 152
let pathOff = 256
let pathCap = 4096
let scratchOff = pathOff + pathCap
let outOff = 8192
let outCap = 65536
let tableOff = outOff + outCap
let entryBytes = 24

(* The first page past both counter tables holds the shadow stack. *)
let shadowOffset fnCount =
  let ends = tableOff + (2 * fnCount * entryBytes) in
  (ends + 4095) land lnot 4095

let requestBytes = Int64.shift_left 1L 33
let label name = "__dark_profile_" ^ name
let enterLabel = label "enter"
let exitLabel = label "exit"
let inputLabel = label "input"
let readBeginLabel = label "read_begin"
let readEndLabel = label "read_end"
let finishLabel = label "finish"
let startLabel = label "start"
let putLabel = label "put"
let flushLabel = label "flush"
let decimalLabel = label "decimal"
let padLabel = label "pad"
let writeDecimalLabel = label "write_decimal"
let nsLabel = label "ns"
let sliceLabel = label "slice"
let monotonicLabel = label "monotonic"
let i32 = Int32.of_int

(* The fns that block for a whole line, key or stream of stdin, and the
   input name of the slice that starts when they return. *)
let inputReaders =
  [
    ("Darklang.Stdlib.Cli.__Stdin.__readLine", "line");
    ("Darklang.Stdlib.Cli.__Stdin.__readKey", "key");
    ("Darklang.Stdlib.Cli.__Stdin.__readAll", "input");
    ("Darklang.Stdlib.Cli.__Stdin.__readExactly", "input");
  ]

(* Synthetic fns the compiler wraps around the program. *)
let excluded =
  [ "_start"; "__dark_compiler_program_entry"; "darkcArguments"; "darkcExit" ]

let isProfiled name = not (List.mem name excluded)

let kindOf name =
  let last =
    match String.rindex_opt name '.' with
    | Some index -> String.sub name (index + 1) (String.length name - index - 1)
    | None -> name
  in
  if String.starts_with ~prefix:"Builtin." name then Builtin
  else if String.starts_with ~prefix:"__closure_" last then Lambda
  else Package

let jsonEscape text =
  let buffer = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string buffer "\\\""
      | '\\' -> Buffer.add_string buffer "\\\\"
      | c when Char.code c < 0x20 ->
          Buffer.add_string buffer (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char buffer c)
    text;
  Buffer.contents buffer

(* One record per fn, in id order: an eight-byte header (text length in the
   low half, kind in the high half), then the row's opening text. *)
let namesBlob (fns : fnInfo list) =
  let buffer = Buffer.create 4096 in
  List.iter
    (fun fn ->
      let kind, kindCode =
        match fn.kind with
        | Package -> ("package", 0L)
        | Builtin -> ("builtin", 1L)
        | Lambda -> ("lambda", 2L)
      in
      let text =
        Printf.sprintf {|{"fn":"%s","kind":"%s","calls":|} (jsonEscape fn.name)
          kind
      in
      Buffer.add_int64_le buffer
        (Int64.logor
           (Int64.of_int (String.length text))
           (Int64.shift_left kindCode 32));
      Buffer.add_string buffer text)
    fns;
  Buffer.contents buffer

(* R11 = the profile area. *)
let loadArea reg = [ loadHeapEnd reg; X.MOV_load (reg, reg, 0l) ]
let saveAll regs = List.map (fun r -> X.PUSH r) regs
let restoreAll regs = List.rev_map (fun r -> X.POP r) regs

let everyRegister =
  X.[ RAX; RBX; RCX; RDX; RSI; RDI; R8; R9; R10; R11; R12; R13 ]

let rdtsc dest =
  [ X.RDTSC; X.SHL_imm (X.RDX, 32); X.OR_reg (X.RAX, X.RDX) ]
  @ if dest = X.RAX then [] else [ X.MOV_reg (dest, X.RAX) ]

(* Append a literal's bytes to the output buffer; RBX = the area. *)
let putLiteral text =
  [
    X.PUSH X.RSI;
    X.PUSH X.RDX;
    X.LEA_rip (X.RSI, X.stringLiteralLabel text);
    X.MOV_load (X.RDX, X.RSI, 8l);
    X.ADD_imm (X.RSI, 16l);
    X.CALL putLabel;
    X.POP X.RDX;
    X.POP X.RSI;
  ]

let putDecimal reg =
  (if reg = X.RAX then [] else [ X.PUSH X.RAX; X.MOV_reg (X.RAX, reg) ])
  @ [ X.CALL decimalLabel ]
  @ if reg = X.RAX then [] else [ X.POP X.RAX ]

(* RAX = RAX / divisor, RDX = remainder; clobbers RCX. *)
let divideBy divisor =
  [ X.XOR_reg (X.RDX, X.RDX) ] @ loadImm64 X.RCX divisor @ [ X.DIV X.RCX ]

(* --- Hooks compiled into every profiled fn ---------------------------- *)

let entryHook id =
  [ X.PUSH X.R11; X.MOV_imm32 (X.R11, i32 id); X.CALL enterLabel; X.POP X.R11 ]

let exitHook = [ X.CALL exitLabel ]

let inputHook name =
  [
    X.PUSH X.R11;
    X.LEA_rip (X.R11, X.stringLiteralLabel name);
    X.CALL inputLabel;
    X.POP X.R11;
  ]

(* Around a read syscall; RDI = the descriptor. *)
let readHooks () =
  let skip = freshLabel "profile_not_stdin" in
  ( [
      X.TEST_reg (X.RDI, X.RDI);
      X.Jcc (X.NE, skip);
      X.CALL readBeginLabel;
      X.Label skip;
    ],
    [ X.CALL readEndLabel ] )

let finishHook () = [ X.CALL finishLabel ]
let startHook () = [ X.CALL startLabel ]

(* Count an allocation of a constant number of bytes. *)
let allocConstant bytes =
  [ X.PUSH X.R11 ] @ loadArea X.R11
  @ [ X.ADD_mem_imm (X.R11, i32 allocOff, i32 bytes); X.POP X.R11 ]

(* Count an allocation whose size is in [size]. *)
let allocRegister size =
  let temps = List.filter (fun r -> r <> size) [ X.R11; X.RAX; X.RCX ] in
  match temps with
  | area :: total :: _ ->
      [ X.PUSH area; X.PUSH total ]
      @ loadArea area
      @ [
          X.MOV_load (total, area, i32 allocOff);
          X.ADD_reg (total, size);
          X.MOV_store (area, i32 allocOff, total);
          X.POP total;
          X.POP area;
        ]
  | _ -> Crash.crash "x64 profile: no temporaries for allocation counting"

(* --- Runtime routines ------------------------------------------------- *)

(* R11 = fn id. Push [fn; clock; allocated]. *)
let genEnter () =
  let overflow = label "too_deep" in
  [ X.Label enterLabel; X.PUSH X.RAX; X.PUSH X.RCX; X.PUSH X.RDX ]
  @ loadArea X.RCX @ rdtsc X.RAX
  @ [
      X.SUB_load (X.RAX, X.RCX, i32 waitedOff);
      X.MOV_load (X.RDX, X.RCX, i32 sspOff);
      X.PUSH X.RCX;
      X.MOV_load (X.RCX, X.RCX, i32 ssEndOff);
      X.CMP_reg (X.RDX, X.RCX);
      X.POP X.RCX;
      X.Jcc (X.AE, overflow);
      X.MOV_store (X.RDX, 0l, X.R11);
      X.MOV_store (X.RDX, 8l, X.RAX);
      X.MOV_load (X.RAX, X.RCX, i32 allocOff);
      X.MOV_store (X.RDX, 16l, X.RAX);
      X.ADD_imm (X.RDX, i32 entryBytes);
      X.MOV_store (X.RCX, i32 sspOff, X.RDX);
      X.POP X.RDX;
      X.POP X.RCX;
      X.POP X.RAX;
      X.RET;
      X.Label overflow;
    ]
  @ emitStringLiteral X.R8 "Out of stack: the profile's call stack is full\n"
  @ [ X.JMP runtimeErrorHandlerLabel ]

(* Pop the call and count it, with its time and allocation, as the
   interpreter does when a frame returns. *)
let genExit () =
  [
    X.Label exitLabel;
    X.PUSH X.RAX;
    X.PUSH X.RCX;
    X.PUSH X.RDX;
    X.PUSH X.R8;
    X.PUSH X.R11;
  ]
  @ loadArea X.RCX @ rdtsc X.RAX
  @ [
      X.SUB_load (X.RAX, X.RCX, i32 waitedOff);
      X.MOV_load (X.RDX, X.RCX, i32 sspOff);
      X.SUB_imm (X.RDX, i32 entryBytes);
      X.MOV_store (X.RCX, i32 sspOff, X.RDX);
      X.SUB_load (X.RAX, X.RDX, 8l);
      X.MOV_load (X.R11, X.RDX, 0l);
      X.MOV_load (X.R8, X.RCX, i32 allocOff);
      X.SUB_load (X.R8, X.RDX, 16l);
      X.LEA_index (X.RDX, X.R11, X.R11, 2, 0l);
      X.SHL_imm (X.RDX, 3);
      X.ADD_reg (X.RDX, X.RCX);
      X.ADD_mem_imm (X.RDX, i32 tableOff, 1l);
      X.ADD_load (X.RAX, X.RDX, i32 (tableOff + 8));
      X.MOV_store (X.RDX, i32 (tableOff + 8), X.RAX);
      X.ADD_load (X.R8, X.RDX, i32 (tableOff + 16));
      X.MOV_store (X.RDX, i32 (tableOff + 16), X.R8);
      X.POP X.R11;
      X.POP X.R8;
      X.POP X.RDX;
      X.POP X.RCX;
      X.POP X.RAX;
      X.RET;
    ]

(* RSI = bytes, RDX = length. Preserves every register. *)
let genPut () =
  let fits = label "put_fits" in
  let copy = label "put_copy" in
  let finished = label "put_done" in
  let saved = X.[ RAX; RCX; RDX; RSI; RDI ] in
  [ X.Label putLabel ] @ saveAll saved
  @ [
      X.MOV_load (X.RAX, X.RBX, i32 outLenOff);
      X.ADD_reg (X.RAX, X.RDX);
      X.CMP_imm (X.RAX, i32 outCap);
      X.Jcc (X.BE, fits);
      X.CALL flushLabel;
      X.Label fits;
      X.MOV_load (X.RDI, X.RBX, i32 outLenOff);
      X.MOV_reg (X.RAX, X.RDI);
      X.ADD_reg (X.RAX, X.RDX);
      X.MOV_store (X.RBX, i32 outLenOff, X.RAX);
      X.LEA_index (X.RDI, X.RBX, X.RDI, 1, i32 outOff);
      X.Label copy;
      X.TEST_reg (X.RDX, X.RDX);
      X.Jcc (X.EQ, finished);
      X.MOV_load_byte (X.RAX, X.RSI, 0l);
      X.MOV_store_byte (X.RDI, 0l, X.RAX);
      X.ADD_imm (X.RSI, 1l);
      X.ADD_imm (X.RDI, 1l);
      X.SUB_imm (X.RDX, 1l);
      X.JMP copy;
      X.Label finished;
    ]
  @ restoreAll saved @ [ X.RET ]

(* Write the output buffer to the profile file. Preserves every register. *)
let genFlush () =
  let loop = label "flush_loop" in
  let finished = label "flush_done" in
  let saved = X.[ RAX; RCX; RDX; RSI; RDI; R11 ] in
  [ X.Label flushLabel ] @ saveAll saved
  @ [
      X.LEA (X.RSI, X.RBX, i32 outOff);
      X.MOV_load (X.RDX, X.RBX, i32 outLenOff);
      X.Label loop;
      X.CMP_imm (X.RDX, 0l);
      X.Jcc (X.LE, finished);
      X.MOV_load (X.RDI, X.RBX, i32 fdOff);
    ]
  @ genWriteSyscall
  @ [
      X.CMP_imm (X.RAX, -4l);
      X.Jcc (X.EQ, loop);
      X.CMP_imm (X.RAX, 0l);
      X.Jcc (X.LE, finished);
      X.ADD_reg (X.RSI, X.RAX);
      X.SUB_reg (X.RDX, X.RAX);
      X.JMP loop;
      X.Label finished;
      X.XOR_reg (X.RAX, X.RAX);
      X.MOV_store (X.RBX, i32 outLenOff, X.RAX);
    ]
  @ restoreAll saved @ [ X.RET ]

(* RAX = value, RDI = destination: its digits, RDI moved past them.
   Preserves every other register. *)
let genWriteDecimal () =
  let loop = label "write_decimal_loop" in
  let copy = label "write_decimal_copy" in
  let saved = X.[ RAX; RCX; RDX; RSI ] in
  [ X.Label writeDecimalLabel ]
  @ saveAll saved
  @ [ X.LEA (X.RSI, X.RBX, i32 (scratchOff + 32)); X.Label loop ]
  @ divideBy 10L
  @ [
      X.ADD_imm (X.RDX, 48l);
      X.SUB_imm (X.RSI, 1l);
      X.MOV_store_byte (X.RSI, 0l, X.RDX);
      X.TEST_reg (X.RAX, X.RAX);
      X.Jcc (X.NE, loop);
      X.LEA (X.RCX, X.RBX, i32 (scratchOff + 32));
      X.Label copy;
      X.MOV_load_byte (X.RAX, X.RSI, 0l);
      X.MOV_store_byte (X.RDI, 0l, X.RAX);
      X.ADD_imm (X.RSI, 1l);
      X.ADD_imm (X.RDI, 1l);
      X.CMP_reg (X.RSI, X.RCX);
      X.Jcc (X.B, copy);
    ]
  @ restoreAll saved @ [ X.RET ]

(* RAX = value: append its decimal digits. Preserves every register. *)
let genDecimal () =
  let saved = X.[ RDX; RSI; RDI ] in
  [ X.Label decimalLabel ] @ saveAll saved
  @ [
      X.LEA (X.RDI, X.RBX, i32 (scratchOff + 64));
      X.MOV_reg (X.RSI, X.RDI);
      X.CALL writeDecimalLabel;
      X.MOV_reg (X.RDX, X.RDI);
      X.SUB_reg (X.RDX, X.RSI);
      X.CALL putLabel;
    ]
  @ restoreAll saved @ [ X.RET ]

(* RAX = value, RCX = width, RDI = destination: the value's last RCX digits,
   zero-padded; RDI moved past them. Preserves every other register. *)
let genPad () =
  let loop = label "pad_loop" in
  let saved = X.[ RAX; RCX; RDX; R8 ] in
  [ X.Label padLabel ] @ saveAll saved
  @ [ X.MOV_reg (X.R8, X.RCX); X.ADD_reg (X.RDI, X.RCX); X.Label loop ]
  @ [ X.XOR_reg (X.RDX, X.RDX); X.MOV_imm32 (X.RCX, 10l); X.DIV X.RCX ]
  @ [
      X.ADD_imm (X.RDX, 48l);
      X.SUB_imm (X.RDI, 1l);
      X.MOV_store_byte (X.RDI, 0l, X.RDX);
      X.SUB_imm (X.R8, 1l);
      X.Jcc (X.NE, loop);
    ]
  @ restoreAll saved
  @ [ X.ADD_reg (X.RDI, X.RCX); X.RET ]

let pad width =
  [ X.PUSH X.RCX; X.MOV_imm32 (X.RCX, i32 width); X.CALL padLabel; X.POP X.RCX ]

(* RAX = CLOCK_MONOTONIC in ns. Clobbers RCX, RDX, RSI, RDI, R11. *)
let genMonotonic () =
  [
    X.Label monotonicLabel;
    X.SUB_imm (X.RSP, 16l);
    X.MOV_imm32 (X.RDI, 1l);
    X.MOV_reg (X.RSI, X.RSP);
    X.MOV_imm32 (X.RAX, 228l);
    X.SYSCALL;
    X.MOV_load (X.RAX, X.RSP, 0l);
    X.IMUL_imm (X.RAX, X.RAX, 1000000000l);
    X.ADD_load (X.RAX, X.RSP, 8l);
    X.ADD_imm (X.RSP, 16l);
    X.RET;
  ]

(* RAX = ticks: RAX = ns, by the slice's NUM/DEN. Preserves every other
   register. *)
let genNs () =
  let huge = label "ns_huge" in
  let finished = label "ns_done" in
  [
    X.Label nsLabel;
    X.PUSH X.RCX;
    X.PUSH X.RDX;
    X.MOV_load (X.RCX, X.RBX, i32 numOff);
    X.MUL X.RCX;
    X.MOV_load (X.RCX, X.RBX, i32 denOff);
    X.CMP_reg (X.RDX, X.RCX);
    X.Jcc (X.AE, huge);
    X.DIV X.RCX;
    X.JMP finished;
    X.Label huge;
    X.MOV_imm32 (X.RAX, -1l);
    X.SHR_imm (X.RAX, 1);
    X.Label finished;
    X.POP X.RDX;
    X.POP X.RCX;
    X.RET;
  ]

(* RBX = the area, RAX = the clock at the slice's end. Writes the slice's
   line and makes the counters the new baseline. Clobbers everything but RBX,
   RBP, RSP, R14 and R15. *)
let genSlice (fnCount : int) (blob : string) =
  let pass1 = label "slice_count" in
  let pass1Next = label "slice_count_next" in
  let pass1Builtin = label "slice_count_builtin" in
  let pass1Done = label "slice_count_done" in
  let pass2 = label "slice_row" in
  let pass2Copy = label "slice_row_copy" in
  let pass2NoComma = label "slice_row_first" in
  let pass2Close = label "slice_row_close" in
  let pass2Done = label "slice_row_done" in
  let positive = label "slice_den_positive" in
  let startRecords =
    [ X.LEA_rip (X.RSI, X.stringLiteralLabel blob); X.ADD_imm (X.RSI, 16l) ]
  in
  let startTables =
    [ X.LEA (X.R13, X.RBX, i32 tableOff) ]
    @ [ X.LEA (X.R8, X.RBX, i32 (tableOff + (fnCount * entryBytes))) ]
    @ loadImm64 X.RCX (Int64.of_int fnCount)
  in
  (* RDX = header word -> RDI = kind, RDX = text length *)
  let readHeader =
    [
      X.MOV_load (X.RDX, X.RSI, 0l);
      X.MOV_reg (X.RDI, X.RDX);
      X.SHR_imm (X.RDI, 32);
      X.MOV_reg32 (X.RDX, X.RDX);
    ]
  in
  let nextRecord =
    [
      X.ADD_reg (X.RSI, X.RDX);
      X.ADD_imm (X.RSI, 8l);
      X.ADD_imm (X.R13, i32 entryBytes);
      X.ADD_imm (X.R8, i32 entryBytes);
      X.SUB_imm (X.RCX, 1l);
    ]
  in
  [
    X.Label sliceLabel;
    X.MOV_reg (X.RCX, X.RAX);
    X.SUB_load (X.RCX, X.RBX, i32 lastClockOff);
    X.MOV_store (X.RBX, i32 lastClockOff, X.RAX);
    X.MOV_store (X.RBX, i32 sliceTicksOff, X.RCX);
    X.MOV_load (X.RAX, X.RBX, i32 allocOff);
    X.MOV_reg (X.RCX, X.RAX);
    X.SUB_load (X.RCX, X.RBX, i32 lastAllocOff);
    X.MOV_store (X.RBX, i32 lastAllocOff, X.RAX);
    X.MOV_store (X.RBX, i32 sliceAllocOff, X.RCX);
    (* ns per tick, over the whole run so far *)
    X.CALL monotonicLabel;
    X.SUB_load (X.RAX, X.RBX, i32 mono0Off);
    X.MOV_store (X.RBX, i32 numOff, X.RAX);
  ]
  @ rdtsc X.RAX
  @ [
      X.SUB_load (X.RAX, X.RBX, i32 tsc0Off);
      X.CMP_imm (X.RAX, 0l);
      X.Jcc (X.GT, positive);
      X.MOV_imm32 (X.RAX, 1l);
      X.Label positive;
      X.MOV_store (X.RBX, i32 denOff, X.RAX);
      (* pass 1: frames (R9), builtin calls (R10), package calls (R12) *)
      X.XOR_reg (X.R9, X.R9);
      X.XOR_reg (X.R10, X.R10);
      X.XOR_reg (X.R12, X.R12);
    ]
  @ startRecords @ startTables
  @ [ X.Label pass1; X.TEST_reg (X.RCX, X.RCX); X.Jcc (X.EQ, pass1Done) ]
  @ [ X.MOV_load (X.RAX, X.R13, 0l); X.SUB_load (X.RAX, X.R8, 0l) ]
  @ readHeader
  @ [
      X.ADD_reg (X.R9, X.RAX);
      X.CMP_imm (X.RDI, 1l);
      X.Jcc (X.EQ, pass1Builtin);
      X.Jcc (X.GT, pass1Next);
      X.ADD_reg (X.R12, X.RAX);
      X.JMP pass1Next;
      X.Label pass1Builtin;
      X.ADD_reg (X.R10, X.RAX);
      X.Label pass1Next;
    ]
  @ nextRecord
  @ [ X.JMP pass1; X.Label pass1Done ]
  @ putLiteral {|{"kind":"slice","index":|}
  @ [
      X.MOV_load (X.RAX, X.RBX, i32 indexOff);
      X.CALL decimalLabel;
      X.ADD_imm (X.RAX, 1l);
      X.MOV_store (X.RBX, i32 indexOff, X.RAX);
    ]
  @ putLiteral {|,"input":"|}
  @ [
      X.MOV_load (X.RSI, X.RBX, i32 inputOff);
      X.MOV_load (X.RDX, X.RSI, 8l);
      X.ADD_imm (X.RSI, 16l);
      X.CALL putLabel;
    ]
  @ putLiteral {|","wallMs":|}
  @ [ X.MOV_load (X.RAX, X.RBX, i32 sliceTicksOff); X.CALL nsLabel ]
  @ divideBy 1000000L
  @ [ X.PUSH X.RDX; X.CALL decimalLabel ]
  @ putLiteral "." @ [ X.POP X.RAX ] @ divideBy 1000L
  @ [ X.LEA (X.RDI, X.RBX, i32 (scratchOff + 128)); X.MOV_reg (X.RSI, X.RDI) ]
  @ pad 3
  @ [ X.MOV_imm32 (X.RDX, 3l); X.CALL putLabel ]
  @ putLiteral {|,"instructions":0,"frames":|}
  @ putDecimal X.R9
  @ putLiteral {|,"builtinCalls":|}
  @ putDecimal X.R10
  @ putLiteral {|,"packageCalls":|}
  @ putDecimal X.R12
  @ putLiteral {|,"allocBytes":|}
  @ [ X.MOV_load (X.RAX, X.RBX, i32 sliceAllocOff); X.CALL decimalLabel ]
  @ putLiteral {|,"fns":[|}
  (* pass 2: a row per fn that was called in this slice; R9 = a row is out *)
  @ [ X.XOR_reg (X.R9, X.R9) ]
  @ startRecords @ startTables
  @ [ X.Label pass2; X.TEST_reg (X.RCX, X.RCX); X.Jcc (X.EQ, pass2Done) ]
  @ [ X.MOV_load (X.RAX, X.R13, 0l); X.SUB_load (X.RAX, X.R8, 0l) ]
  @ readHeader
  @ [
      X.TEST_reg (X.RAX, X.RAX);
      X.Jcc (X.EQ, pass2Copy);
      X.CMP_imm (X.RDI, 2l);
      X.Jcc (X.EQ, pass2Copy);
      X.TEST_reg (X.R9, X.R9);
      X.Jcc (X.EQ, pass2NoComma);
    ]
  @ putLiteral ","
  @ [
      X.Label pass2NoComma;
      X.MOV_imm32 (X.R9, 1l);
      X.ADD_imm (X.RSI, 8l);
      X.CALL putLabel;
      X.SUB_imm (X.RSI, 8l);
      X.CALL decimalLabel;
    ]
  @ putLiteral {|,"ns":|}
  @ [
      X.MOV_load (X.RAX, X.R13, 8l);
      X.SUB_load (X.RAX, X.R8, 8l);
      X.CALL nsLabel;
      X.CALL decimalLabel;
      X.CMP_imm (X.RDI, 1l);
      X.Jcc (X.NE, pass2Close);
    ]
  @ putLiteral {|,"allocBytes":|}
  @ [
      X.MOV_load (X.RAX, X.R13, 16l);
      X.SUB_load (X.RAX, X.R8, 16l);
      X.CALL decimalLabel;
      X.Label pass2Close;
    ]
  @ putLiteral "}" @ [ X.Label pass2Copy ]
  @ List.concat_map
      (fun offset ->
        [
          X.MOV_load (X.RAX, X.R13, i32 offset);
          X.MOV_store (X.R8, i32 offset, X.RAX);
        ])
      [ 0; 8; 16 ]
  @ nextRecord
  @ [ X.JMP pass2; X.Label pass2Done ]
  @ putLiteral "]}\n"
  @ [ X.CALL flushLabel; X.RET ]

(* R11 = the input name literal. A fn that reads input was called: the slice
   so far ends, and the next is named after this read. Writing the slice is
   left out of the clock, as a wait is. *)
let genInput () =
  let rec indexOf i = function
    | [] -> Crash.crash "x64 profile: R11 is not saved"
    | r :: rest -> if r = X.R11 then i else indexOf (i + 1) rest
  in
  let savedR11 =
    8 * (List.length everyRegister - 1 - indexOf 0 everyRegister)
  in
  [ X.Label inputLabel ] @ saveAll everyRegister @ loadArea X.RBX @ rdtsc X.RAX
  @ [
      X.MOV_store (X.RBX, i32 inputStartOff, X.RAX);
      X.SUB_load (X.RAX, X.RBX, i32 waitedOff);
      X.CALL sliceLabel;
      (* the caller's R11, from where saveAll put it *)
      X.MOV_load (X.R11, X.RSP, i32 savedR11);
      X.MOV_store (X.RBX, i32 inputOff, X.R11);
    ]
  @ rdtsc X.RAX
  @ [
      X.SUB_load (X.RAX, X.RBX, i32 inputStartOff);
      X.ADD_load (X.RAX, X.RBX, i32 waitedOff);
      X.MOV_store (X.RBX, i32 waitedOff, X.RAX);
    ]
  @ restoreAll everyRegister @ [ X.RET ]

(* Around a read of stdin: the time it blocks is left out of the clock. *)
let genRead () =
  let notWaiting = label "read_end_skip" in
  [ X.Label readBeginLabel; X.PUSH X.RAX; X.PUSH X.RCX; X.PUSH X.RDX ]
  @ loadArea X.RCX @ rdtsc X.RAX
  @ [
      X.MOV_store (X.RCX, i32 waitStartOff, X.RAX);
      X.POP X.RDX;
      X.POP X.RCX;
      X.POP X.RAX;
      X.RET;
      X.Label readEndLabel;
      X.PUSH X.RAX;
      X.PUSH X.RCX;
      X.PUSH X.RDX;
      X.PUSH X.R11;
    ]
  @ loadArea X.RCX
  @ [
      X.MOV_load (X.R11, X.RCX, i32 waitStartOff);
      X.TEST_reg (X.R11, X.R11);
      X.Jcc (X.EQ, notWaiting);
    ]
  @ rdtsc X.RAX
  @ [
      X.SUB_reg (X.RAX, X.R11);
      X.ADD_load (X.RAX, X.RCX, i32 waitedOff);
      X.MOV_store (X.RCX, i32 waitedOff, X.RAX);
      X.XOR_reg (X.RAX, X.RAX);
      X.MOV_store (X.RCX, i32 waitStartOff, X.RAX);
      X.Label notWaiting;
      X.POP X.R11;
      X.POP X.RDX;
      X.POP X.RCX;
      X.POP X.RAX;
      X.RET;
    ]

(* End the run: charge the calls still open, close the last slice, close the
   file and name it on stderr. Preserves every register. *)
let genFinish (fnCount : int) =
  let finished = label "finish_done" in
  let openLoop = label "finish_open" in
  let openDone = label "finish_open_done" in
  let failed = label "finish_failed" in
  let report = label "finish_report" in
  let writeStderr =
    [ X.MOV_imm32 (X.RDI, 2l); X.MOV_imm32 (X.RAX, 1l); X.SYSCALL ]
  in
  let writeLiteral text =
    emitStringLiteral X.RSI text
    @ [ X.MOV_load (X.RDX, X.RSI, 8l); X.ADD_imm (X.RSI, 16l) ]
    @ writeStderr
  in
  [ X.Label finishLabel ] @ saveAll everyRegister @ loadArea X.RBX
  @ [
      X.MOV_load (X.RAX, X.RBX, i32 doneOff);
      X.TEST_reg (X.RAX, X.RAX);
      X.Jcc (X.NE, finished);
      X.MOV_imm32 (X.RAX, 1l);
      X.MOV_store (X.RBX, i32 doneOff, X.RAX);
    ]
  @ rdtsc X.R12
  @ [
      X.SUB_load (X.R12, X.RBX, i32 waitedOff);
      X.MOV_load (X.R13, X.RBX, i32 allocOff);
      X.LEA (X.RSI, X.RBX, i32 (shadowOffset fnCount));
      X.MOV_load (X.RDI, X.RBX, i32 sspOff);
      X.Label openLoop;
      X.CMP_reg (X.RSI, X.RDI);
      X.Jcc (X.AE, openDone);
      X.MOV_load (X.R11, X.RSI, 0l);
      X.LEA_index (X.RDX, X.R11, X.R11, 2, 0l);
      X.SHL_imm (X.RDX, 3);
      X.ADD_reg (X.RDX, X.RBX);
      X.ADD_mem_imm (X.RDX, i32 tableOff, 1l);
      X.MOV_reg (X.RAX, X.R12);
      X.SUB_load (X.RAX, X.RSI, 8l);
      X.ADD_load (X.RAX, X.RDX, i32 (tableOff + 8));
      X.MOV_store (X.RDX, i32 (tableOff + 8), X.RAX);
      X.MOV_reg (X.RAX, X.R13);
      X.SUB_load (X.RAX, X.RSI, 16l);
      X.ADD_load (X.RAX, X.RDX, i32 (tableOff + 16));
      X.MOV_store (X.RDX, i32 (tableOff + 16), X.RAX);
      X.ADD_imm (X.RSI, i32 entryBytes);
      X.JMP openLoop;
      X.Label openDone;
      X.MOV_reg (X.RAX, X.R12);
      X.CALL sliceLabel;
      X.CALL flushLabel;
      X.MOV_load (X.RDI, X.RBX, i32 fdOff);
      X.MOV_imm32 (X.RAX, 3l);
      X.SYSCALL;
      X.MOV_load (X.RAX, X.RBX, i32 fdOff);
      X.CMP_imm (X.RAX, 0l);
      X.Jcc (X.LT, failed);
    ]
  @ writeLiteral "profile  "
  @ [ X.JMP report; X.Label failed ]
  @ writeLiteral "error: could not write the profile "
  @ [
      X.Label report;
      X.LEA (X.RSI, X.RBX, i32 pathOff);
      X.MOV_load (X.RDX, X.RBX, i32 pathLenOff);
    ]
  @ writeStderr @ writeLiteral "\n" @ [ X.Label finished ]
  @ restoreAll everyRegister @ [ X.RET ]

(* Civil date from days since 1970-01-01 (Howard Hinnant's days_from_civil
   inverse). RAX = days in; R8 = year, R9 = month, R10 = day out. Clobbers
   RAX, RCX, RDX, R11, R12, R13. *)
let civilFromDays =
  let marchOrLater = label "civil_march" in
  let yearDone = label "civil_year" in
  let mov dst src = X.MOV_reg (dst, src) in
  [ X.ADD_imm (X.RAX, 719468l); mov X.R11 X.RAX ]
  @ divideBy 146097L
  (* R12 = era, R13 = doe *)
  @ [ mov X.R12 X.RAX; mov X.R13 X.R11; X.IMUL_imm (X.RAX, X.RAX, 146097l) ]
  @ [ X.SUB_reg (X.R13, X.RAX) ]
  (* yoe = (doe - doe/1460 + doe/36524 - doe/146096) / 365 -> R11 *)
  @ [ mov X.R11 X.R13; mov X.RAX X.R13 ]
  @ divideBy 1460L
  @ [ X.SUB_reg (X.R11, X.RAX); mov X.RAX X.R13 ]
  @ divideBy 36524L
  @ [ X.ADD_reg (X.R11, X.RAX); mov X.RAX X.R13 ]
  @ divideBy 146096L
  @ [ X.SUB_reg (X.R11, X.RAX); mov X.RAX X.R11 ]
  @ divideBy 365L
  @ [ mov X.R11 X.RAX ]
  (* year = yoe + era*400 -> R8 *)
  @ [ X.IMUL_imm (X.R8, X.R12, 400l); X.ADD_reg (X.R8, X.R11) ]
  (* doy = doe - (365*yoe + yoe/4 - yoe/100) -> R13 *)
  @ [ X.IMUL_imm (X.R12, X.R11, 365l); mov X.RAX X.R11 ]
  @ divideBy 4L
  @ [ X.ADD_reg (X.R12, X.RAX); mov X.RAX X.R11 ]
  @ divideBy 100L
  @ [ X.SUB_reg (X.R12, X.RAX); X.SUB_reg (X.R13, X.R12) ]
  (* mp = (5*doy + 2)/153 -> R12 *)
  @ [ X.IMUL_imm (X.RAX, X.R13, 5l); X.ADD_imm (X.RAX, 2l) ]
  @ divideBy 153L
  @ [ mov X.R12 X.RAX ]
  (* day = doy - (153*mp + 2)/5 + 1 -> R10 *)
  @ [ X.IMUL_imm (X.RAX, X.R12, 153l); X.ADD_imm (X.RAX, 2l) ]
  @ divideBy 5L
  @ [ mov X.R10 X.R13; X.SUB_reg (X.R10, X.RAX); X.ADD_imm (X.R10, 1l) ]
  (* month = mp < 10 ? mp + 3 : mp - 9 -> R9; year += month <= 2 *)
  @ [
      mov X.R9 X.R12;
      X.CMP_imm (X.R12, 10l);
      X.Jcc (X.LT, marchOrLater);
      X.SUB_imm (X.R9, 9l);
      X.JMP yearDone;
      X.Label marchOrLater;
      X.ADD_imm (X.R9, 3l);
      X.Label yearDone;
      X.CMP_imm (X.R9, 2l);
      X.SETcc (X.BE, X.RAX);
      X.MOVZX_byte (X.RAX, X.RAX);
      X.ADD_reg (X.R8, X.RAX);
    ]

(* Every directory on the way to [directory], outermost first. *)
let directoryPrefixes directory =
  let parts = String.split_on_char '/' directory in
  let rec build acc prefix = function
    | [] -> List.rev acc
    | "" :: rest -> build acc prefix rest
    | part :: rest ->
        let path =
          if prefix = "" && String.starts_with ~prefix:"/" directory then
            "/" ^ part
          else if prefix = "" then part
          else prefix ^ "/" ^ part
        in
        build (path :: acc) path rest
  in
  build [] "" parts

(* Map the area, point the heap-end word at it, open the profile file and
   write the run line. Runs in _start after heap set-up, where [RBP] is the
   root frame that holds argc and argv. *)
let genStart fnCount (directory : string) (commit : string) =
  let retry = label "start_map" in
  let mapped = label "start_mapped" in
  let argLoop = label "start_arg" in
  let argDone = label "start_args_done" in
  let firstArg = label "start_first_arg" in
  let charLoop = label "start_char" in
  let charNext = label "start_char_next" in
  let charPlain = label "start_char_plain" in
  let charControl = label "start_char_control" in
  let charDone = label "start_char_done" in
  let directory =
    if String.length directory > 1 && String.ends_with ~suffix:"/" directory
    then String.sub directory 0 (String.length directory - 1)
    else directory
  in
  let copyLiteral text =
    let loop = freshLabel "profile_copy" in
    let finished = freshLabel "profile_copy_done" in
    emitStringLiteral X.RSI text
    @ [
        X.MOV_load (X.RCX, X.RSI, 8l);
        X.ADD_imm (X.RSI, 16l);
        X.Label loop;
        X.TEST_reg (X.RCX, X.RCX);
        X.Jcc (X.EQ, finished);
        X.MOV_load_byte (X.RAX, X.RSI, 0l);
        X.MOV_store_byte (X.RDI, 0l, X.RAX);
        X.ADD_imm (X.RSI, 1l);
        X.ADD_imm (X.RDI, 1l);
        X.SUB_imm (X.RCX, 1l);
        X.JMP loop;
        X.Label finished;
      ]
  in
  let putByte byte =
    [
      X.MOV_imm32 (X.RAX, i32 byte);
      X.MOV_store_byte (X.RDI, 0l, X.RAX);
      X.ADD_imm (X.RDI, 1l);
    ]
  in
  let mkdirs =
    directoryPrefixes directory
    |> List.concat_map (fun prefix ->
        emitStringLiteral X.RDI (prefix ^ "\000")
        @ [
            X.ADD_imm (X.RDI, 16l);
            X.MOV_imm32 (X.RSI, 0o755l);
            X.MOV_imm32 (X.RAX, 83l);
            X.SYSCALL;
          ])
  in
  (* Scratch words for the wall-clock time. *)
  let seconds = scratchOff + 192 in
  let nanoseconds = scratchOff + 200 in
  let year = scratchOff + 208 in
  let month = scratchOff + 216 in
  let day = scratchOff + 224 in
  let secondOfDay = scratchOff + 232 in
  let field offset width =
    [ X.MOV_load (X.RAX, X.RBX, i32 offset) ] @ pad width
  in
  let timeOfDay separator =
    [ X.MOV_load (X.RAX, X.RBX, i32 secondOfDay) ]
    @ divideBy 3600L @ pad 2
    @ (match separator with Some c -> putByte (Char.code c) | None -> [])
    @ [ X.MOV_load (X.RAX, X.RBX, i32 secondOfDay) ]
    @ divideBy 3600L
    @ [ X.MOV_reg (X.RAX, X.RDX) ]
    @ divideBy 60L @ pad 2
    @ (match separator with Some c -> putByte (Char.code c) | None -> [])
    @ [ X.MOV_load (X.RAX, X.RBX, i32 secondOfDay) ]
    @ divideBy 60L
    @ [ X.MOV_reg (X.RAX, X.RDX) ]
    @ pad 2
  in
  [ X.Label startLabel ] @ saveAll everyRegister
  @ loadImm64 X.RSI requestBytes
  @ [ X.Label retry; X.XOR_reg (X.RDI, X.RDI); X.MOV_imm32 (X.RDX, 3l) ]
  @ [ X.MOV_imm32 (X.R10, 0x4022l); X.MOV_imm32 (X.R8, -1l) ]
  @ [ X.XOR_reg (X.R9, X.R9); X.MOV_imm32 (X.RAX, 9l); X.SYSCALL ]
  @ [
      X.CMP_imm (X.RAX, -4096l);
      X.Jcc (X.BE, mapped);
      X.SHR_imm (X.RSI, 1);
      X.CMP_imm (X.RSI, 0x1000000l);
      X.Jcc (X.AE, retry);
    ]
  @ emitStringLiteral X.RSI "Out of memory for the profile\n"
  @ [
      X.MOV_load (X.RDX, X.RSI, 8l);
      X.ADD_imm (X.RSI, 16l);
      X.MOV_imm32 (X.RDI, 2l);
    ]
  @ genWriteSyscall @ loadImm64 X.RDI 1L @ genExitSyscall
  @ [
      X.Label mapped;
      X.MOV_reg (X.RBX, X.RAX);
      loadHeapEnd X.RAX;
      X.SUB_imm (X.RAX, 8l);
      X.MOV_store (freeListBase, i32 heapEndOffset, X.RAX);
      X.MOV_store (X.RAX, 0l, X.RBX);
      X.LEA (X.RAX, X.RBX, i32 (shadowOffset fnCount));
      X.MOV_store (X.RBX, i32 sspOff, X.RAX);
      X.MOV_reg (X.RAX, X.RBX);
      X.ADD_reg (X.RAX, X.RSI);
      X.SUB_imm (X.RAX, i32 entryBytes);
      X.MOV_store (X.RBX, i32 ssEndOff, X.RAX);
      X.MOV_imm32 (X.RAX, -1l);
      X.MOV_store (X.RBX, i32 fdOff, X.RAX);
    ]
  @ emitStringLiteral X.RAX ""
  @ [ X.MOV_store (X.RBX, i32 inputOff, X.RAX) ]
  @ rdtsc X.RAX
  @ [
      X.MOV_store (X.RBX, i32 tsc0Off, X.RAX);
      X.CALL monotonicLabel;
      X.MOV_store (X.RBX, i32 mono0Off, X.RAX);
      (* clock_gettime(CLOCK_REALTIME) *)
      X.XOR_reg (X.RDI, X.RDI);
      X.LEA (X.RSI, X.RBX, i32 seconds);
      X.MOV_imm32 (X.RAX, 228l);
      X.SYSCALL;
      X.MOV_load (X.RAX, X.RBX, i32 seconds);
    ]
  @ divideBy 86400L
  @ [ X.MOV_store (X.RBX, i32 secondOfDay, X.RDX) ]
  @ civilFromDays
  @ [
      X.MOV_store (X.RBX, i32 year, X.R8);
      X.MOV_store (X.RBX, i32 month, X.R9);
      X.MOV_store (X.RBX, i32 day, X.R10);
    ]
  (* the file: <directory>/<yyyyMMdd-HHmmss>-<pid>.jsonl *)
  @ mkdirs
  @ [ X.LEA (X.RDI, X.RBX, i32 pathOff) ]
  @ copyLiteral (directory ^ "/")
  @ field year 4 @ field month 2 @ field day 2
  @ putByte (Char.code '-')
  @ timeOfDay None
  @ putByte (Char.code '-')
  @ [ X.PUSH X.RDI; X.MOV_imm32 (X.RAX, 39l); X.SYSCALL; X.POP X.RDI ]
  @ [ X.CALL writeDecimalLabel ]
  @ copyLiteral ".jsonl"
  @ [
      X.LEA (X.RAX, X.RBX, i32 pathOff);
      X.MOV_reg (X.RCX, X.RDI);
      X.SUB_reg (X.RCX, X.RAX);
      X.MOV_store (X.RBX, i32 pathLenOff, X.RCX);
    ]
  @ putByte 0
  (* open(path, O_WRONLY|O_CREAT|O_TRUNC|O_CLOEXEC, 0644) *)
  @ [
      X.LEA (X.RDI, X.RBX, i32 pathOff);
      X.MOV_imm32 (X.RSI, 0x80241l);
      X.MOV_imm32 (X.RDX, 0o644l);
      X.MOV_imm32 (X.RAX, 2l);
      X.SYSCALL;
      X.MOV_store (X.RBX, i32 fdOff, X.RAX);
    ]
  (* the run line *)
  @ putLiteral {|{"kind":"run","command":"|}
  @ [
      X.MOV_load (X.R12, X.RBP, 0l);
      X.MOV_load (X.R13, X.R12, 8l);
      X.ADD_imm (X.R12, 16l);
      X.XOR_reg (X.R9, X.R9);
      X.Label argLoop;
      X.CMP_reg (X.R9, X.R13);
      X.Jcc (X.GE, argDone);
      X.TEST_reg (X.R9, X.R9);
      X.Jcc (X.EQ, firstArg);
    ]
  @ putLiteral " "
  @ [
      X.Label firstArg;
      X.MOV_load (X.R10, X.R12, 0l);
      X.Label charLoop;
      X.MOV_load_byte (X.RAX, X.R10, 0l);
      X.TEST_reg (X.RAX, X.RAX);
      X.Jcc (X.EQ, charDone);
      X.CMP_imm (X.RAX, 0x20l);
      X.Jcc (X.B, charControl);
      X.CMP_imm (X.RAX, 0x22l);
      X.Jcc (X.EQ, label "start_char_escape");
      X.CMP_imm (X.RAX, 0x5Cl);
      X.Jcc (X.NE, charPlain);
      X.Label (label "start_char_escape");
    ]
  @ putLiteral "\\"
  @ [
      X.Label charPlain;
      X.LEA (X.RSI, X.R10, 0l);
      X.MOV_imm32 (X.RDX, 1l);
      X.CALL putLabel;
      X.JMP charNext;
      X.Label charControl;
    ]
  @ putLiteral "\\u00"
  @ [
      X.LEA (X.RDI, X.RBX, i32 (scratchOff + 128));
      X.MOV_reg (X.RSI, X.RDI);
      X.MOV_reg (X.RCX, X.RAX);
      X.SHR_imm (X.RAX, 4);
      X.ADD_imm (X.RAX, 48l);
      X.MOV_store_byte (X.RDI, 0l, X.RAX);
      X.MOV_reg (X.RAX, X.RCX);
      X.AND_imm (X.RAX, 15l);
      X.CMP_imm (X.RAX, 10l);
      X.Jcc (X.LT, label "start_hex_digit");
      X.ADD_imm (X.RAX, 39l);
      X.Label (label "start_hex_digit");
      X.ADD_imm (X.RAX, 48l);
      X.MOV_store_byte (X.RDI, 1l, X.RAX);
      X.MOV_imm32 (X.RDX, 2l);
      X.CALL putLabel;
      X.Label charNext;
      X.ADD_imm (X.R10, 1l);
      X.JMP charLoop;
      X.Label charDone;
      X.ADD_imm (X.R12, 8l);
      X.ADD_imm (X.R9, 1l);
      X.JMP argLoop;
      X.Label argDone;
    ]
  @ putLiteral
      (Printf.sprintf {|","build":"compiled","commit":"%s","started":"|}
         (jsonEscape commit))
  @ [ X.LEA (X.RDI, X.RBX, i32 (scratchOff + 128)); X.PUSH X.RDI ]
  @ field year 4
  @ putByte (Char.code '-')
  @ field month 2
  @ putByte (Char.code '-')
  @ field day 2
  @ putByte (Char.code 'T')
  @ timeOfDay (Some ':')
  @ putByte (Char.code '.')
  @ [ X.MOV_load (X.RAX, X.RBX, i32 nanoseconds) ]
  @ divideBy 100L @ pad 7
  @ putByte (Char.code 'Z')
  @ [
      X.POP X.RSI;
      X.MOV_reg (X.RDX, X.RDI);
      X.SUB_reg (X.RDX, X.RSI);
      X.CALL putLabel;
    ]
  @ putLiteral "\"}\n" @ [ X.CALL flushLabel ]
  (* the first slice starts once the profile is set up *)
  @ rdtsc X.RAX
  @ [ X.MOV_store (X.RBX, i32 lastClockOff, X.RAX) ]
  @ restoreAll everyRegister @ [ X.RET ]

(* Every routine a profiled executable calls. [fns] is in id order. *)
let genRuntime ~directory ~commit (fns : fnInfo list) =
  let blob = namesBlob fns in
  let fnCount = List.length fns in
  genEnter () @ genExit () @ genPut () @ genFlush () @ genWriteDecimal ()
  @ genDecimal () @ genPad () @ genMonotonic () @ genNs ()
  @ genSlice fnCount blob @ genInput () @ genRead () @ genFinish fnCount
  @ genStart fnCount directory commit
