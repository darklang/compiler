(* ARM64Profile.ml - Generate the runtime of a profiled Linux ARM64 executable (--profile). *)

(* The same file as an x64 profiled build writes (X64Profile): a "run" line,
   a "slice" line each time a fn that reads stdin is called, and one at exit.
   Each compiled fn counts its calls and inclusive time on entry and exit; the
   clock is the virtual counter less the time spent blocked in read(0) and
   writing slices, converted to ns with its frequency when a slice is written.

   The profile area is a separate NORESERVE mapping whose address is kept in
   the X27 table:

   [header][path][scratch][output buffer][counters][previous counters][shadow stack]

   Counters and previous counters hold [calls; ticks; allocated] per fn. The
   shadow stack holds [fn; start clock; allocated at start] per open call.
   Routines keep the area in X19. *)

open ARM64CodeGenTypes
module S = Symbolic

let sspOff = 0
let ssEndOff = 8
let waitedOff = 16
let waitStartOff = 24
let allocOff = 32
let freqOff = 40
let lastClockOff = 56
let lastAllocOff = 64
let indexOff = 72
let fdOff = 80
let inputOff = 88
let outLenOff = 96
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
  let tables = tableOff + (2 * fnCount * entryBytes) in
  (tables + 4095) / 4096 * 4096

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
let imm = ARM64Operands.loadImmediate
let literal = HeapAllocation.loadStringLiteralPointer

(* Linux ARM64 syscall numbers *)
let sysWrite = 64
let sysClose = 57
let sysOpenat = 56
let sysMkdirat = 34
let sysClockGettime = 113
let sysGetpid = 172
let sysMmap = 222
let sysExit = 93
let syscall number = [ S.MOVZ (S.X8, number, 0); S.SVC 0 ]

(* dest = base + offset *)
let addressOf dest base offset =
  if offset < 4096 then [ S.ADD_imm (dest, base, offset) ]
  else if dest = base then
    Crash.crash "ARM64 profile: a large offset needs another register"
  else imm dest (Int64.of_int offset) @ [ S.ADD_reg (dest, base, dest) ]

(* Save and restore registers on the stack, two per slot. *)
let saveRegs regs =
  let regs = if List.length regs mod 2 = 1 then regs @ [ S.X29 ] else regs in
  let bytes = List.length regs * 8 in
  let rec pairs offset = function
    | a :: b :: rest -> S.STP (a, b, S.SP, offset) :: pairs (offset + 16) rest
    | _ -> []
  in
  let rec unpairs offset = function
    | a :: b :: rest -> S.LDP (a, b, S.SP, offset) :: unpairs (offset + 16) rest
    | _ -> []
  in
  ( S.SUB_imm (S.SP, S.SP, bytes) :: pairs 0 regs,
    unpairs 0 regs @ [ S.ADD_imm (S.SP, S.SP, bytes) ] )

let everyRegister =
  S.
    [
      X0;
      X1;
      X2;
      X3;
      X4;
      X5;
      X6;
      X7;
      X8;
      X9;
      X10;
      X11;
      X12;
      X13;
      X14;
      X15;
      X16;
      X17;
      X19;
      X20;
      X21;
      X22;
      X23;
      X24;
      X25;
      X26;
      X30;
    ]

(* Call a routine from generated code: X30 is kept. *)
let call target =
  [
    S.STP_pre (S.X17, S.X30, S.SP, -16);
    S.BL target;
    S.LDP_post (S.X17, S.X30, S.SP, 16);
  ]

let loadArea reg = [ S.LDR (reg, S.X27, profileAreaOffset) ]

(* dest = src / divisor, rem = src - dest * divisor; clobbers X15 *)
let divideBy dest rem src divisor =
  imm S.X15 divisor
  @ [ S.UDIV (dest, src, S.X15); S.MSUB (rem, dest, S.X15, src) ]

(* Append a literal's bytes to the output buffer. *)
let putLiteral text =
  [ S.STP_pre (S.X1, S.X2, S.SP, -16) ]
  @ literal S.X1 text
  @ [ S.LDR (S.X2, S.X1, 8); S.ADD_imm (S.X1, S.X1, 16); S.BL putLabel ]
  @ [ S.LDP_post (S.X1, S.X2, S.SP, 16) ]

let putDecimal reg =
  [
    S.STP_pre (S.X0, S.X30, S.SP, -16); S.MOV_reg (S.X0, reg); S.BL decimalLabel;
  ]
  @ [ S.LDP_post (S.X0, S.X30, S.SP, 16) ]

(* --- Hooks compiled into every profiled fn ---------------------------- *)

let entryHook id =
  [ S.STP_pre (S.X16, S.X30, S.SP, -16) ]
  @ imm S.X16 (Int64.of_int id)
  @ [ S.BL enterLabel; S.LDP_post (S.X16, S.X30, S.SP, 16) ]

let exitHook = call exitLabel

let inputHook name =
  [ S.STP_pre (S.X16, S.X30, S.SP, -16) ]
  @ literal S.X16 name
  @ [ S.BL inputLabel; S.LDP_post (S.X16, S.X30, S.SP, 16) ]

(* Around a read syscall; X0 = the descriptor. *)
let readHooks skip =
  ( [ S.CBNZ (S.X0, skip) ] @ call readBeginLabel @ [ S.Label skip ],
    call readEndLabel )

let finishHook = call finishLabel
let startHook = call startLabel

(* Count an allocation whose size is in [size]. *)
let allocRegister size =
  match List.filter (fun r -> r <> size) S.[ X16; X17; X9 ] with
  | area :: total :: _ ->
      [ S.STP_pre (area, total, S.SP, -16) ]
      @ loadArea area
      @ [
          S.LDR (total, area, allocOff);
          S.ADD_reg (total, total, size);
          S.STR (total, area, allocOff);
          S.LDP_post (area, total, S.SP, 16);
        ]
  | _ -> Crash.crash "ARM64 profile: no temporaries for allocation counting"

(* Count an allocation of a constant number of bytes. *)
let allocConstant bytes =
  if bytes < 4096 then
    [ S.STP_pre (S.X16, S.X17, S.SP, -16) ]
    @ loadArea S.X16
    @ [
        S.LDR (S.X17, S.X16, allocOff);
        S.ADD_imm (S.X17, S.X17, bytes);
        S.STR (S.X17, S.X16, allocOff);
        S.LDP_post (S.X16, S.X17, S.SP, 16);
      ]
  else
    [ S.STP_pre (S.X15, S.X30, S.SP, -16) ]
    @ imm S.X15 (Int64.of_int bytes)
    @ allocRegister S.X15
    @ [ S.LDP_post (S.X15, S.X30, S.SP, 16) ]

(* --- Runtime routines ------------------------------------------------- *)

(* X16 = fn id. Push [fn; clock; allocated]. *)
let genEnter () =
  let overflow = label "too_deep" in
  let save, restore = saveRegs S.[ X9; X10; X11; X12 ] in
  [ S.Label enterLabel ] @ save @ loadArea S.X9
  @ [
      S.MRS_CNTVCT S.X10;
      S.LDR (S.X11, S.X9, waitedOff);
      S.SUB_reg (S.X10, S.X10, S.X11);
      S.LDR (S.X11, S.X9, sspOff);
      S.LDR (S.X12, S.X9, ssEndOff);
      S.CMP_reg (S.X11, S.X12);
      S.B_cond_label (S.HS, overflow);
      S.STR (S.X16, S.X11, 0);
      S.STR (S.X10, S.X11, 8);
      S.LDR (S.X10, S.X9, allocOff);
      S.STR (S.X10, S.X11, 16);
      S.ADD_imm (S.X11, S.X11, entryBytes);
      S.STR (S.X11, S.X9, sspOff);
    ]
  @ restore
  @ [ S.RET; S.Label overflow ]
  @ literal S.X0 "Out of stack: the profile's call stack is full\n"
  @ [ S.MOVZ (S.X3, 0, 0); S.B_label runtimeErrorHelperLabel ]

(* X12 = fn id, X13 = this many calls, X10 = ticks, X11 = bytes: add them to
   the fn's counters. Clobbers X12, X14, X15. *)
let countInto =
  [ S.MOVZ (S.X14, entryBytes, 0); S.MUL (S.X12, S.X12, S.X14) ]
  @ [ S.ADD_reg (S.X12, S.X12, S.X19) ]
  @ addressOf S.X14 S.X12 tableOff
  @ [ S.MOV_reg (S.X12, S.X14) ]
  @ List.concat_map
      (fun (offset, amount) ->
        [
          S.LDR (S.X14, S.X12, offset);
          S.ADD_reg (S.X14, S.X14, amount);
          S.STR (S.X14, S.X12, offset);
        ])
      [ (0, S.X13); (8, S.X10); (16, S.X11) ]

(* Pop the call and count it, with its time and allocation, as the
   interpreter does when a frame returns. *)
let genExit () =
  let save, restore = saveRegs S.[ X9; X10; X11; X12; X13; X14; X15; X19 ] in
  [ S.Label exitLabel ] @ save @ loadArea S.X19
  @ [
      S.MRS_CNTVCT S.X10;
      S.LDR (S.X11, S.X19, waitedOff);
      S.SUB_reg (S.X10, S.X10, S.X11);
      S.LDR (S.X9, S.X19, sspOff);
      S.SUB_imm (S.X9, S.X9, entryBytes);
      S.STR (S.X9, S.X19, sspOff);
      S.LDR (S.X11, S.X9, 8);
      S.SUB_reg (S.X10, S.X10, S.X11);
      S.LDR (S.X11, S.X19, allocOff);
      S.LDR (S.X12, S.X9, 16);
      S.SUB_reg (S.X11, S.X11, S.X12);
      S.LDR (S.X12, S.X9, 0);
      S.MOVZ (S.X13, 1, 0);
    ]
  @ countInto @ restore @ [ S.RET ]

(* X1 = bytes, X2 = length. Preserves every register. *)
let genPut () =
  let fits = label "put_fits" in
  let copy = label "put_copy" in
  let finished = label "put_done" in
  let save, restore = saveRegs S.[ X9; X10; X11; X12; X13; X30 ] in
  [ S.Label putLabel ] @ save
  @ [
      S.LDR (S.X9, S.X19, outLenOff);
      S.ADD_reg (S.X9, S.X9, S.X2);
      S.MOVZ (S.X10, 1, 16);
      S.CMP_reg (S.X9, S.X10);
      S.B_cond_label (S.LS, fits);
      S.BL flushLabel;
      S.Label fits;
      S.LDR (S.X9, S.X19, outLenOff);
      S.ADD_reg (S.X10, S.X9, S.X2);
      S.STR (S.X10, S.X19, outLenOff);
      S.MOVZ (S.X10, outOff, 0);
      S.ADD_reg (S.X9, S.X9, S.X10);
      S.ADD_reg (S.X9, S.X19, S.X9);
      S.MOV_reg (S.X10, S.X1);
      S.MOV_reg (S.X11, S.X2);
      S.Label copy;
      S.CBZ (S.X11, finished);
      S.LDRB_imm (S.X12, S.X10, 0);
      S.STRB (S.X12, S.X9, 0);
      S.ADD_imm (S.X10, S.X10, 1);
      S.ADD_imm (S.X9, S.X9, 1);
      S.SUB_imm (S.X11, S.X11, 1);
      S.B_label copy;
      S.Label finished;
    ]
  @ restore @ [ S.RET ]

(* Write the output buffer to the profile file. Preserves every register. *)
let genFlush () =
  let loop = label "flush_loop" in
  let finished = label "flush_done" in
  let save, restore = saveRegs S.[ X0; X1; X2; X8; X9; X30 ] in
  [ S.Label flushLabel ] @ save
  @ [
      S.MOVZ (S.X9, outOff, 0);
      S.ADD_reg (S.X1, S.X19, S.X9);
      S.LDR (S.X2, S.X19, outLenOff);
      S.Label loop;
      S.CMP_imm (S.X2, 0);
      S.B_cond_label (S.LE, finished);
      S.LDR (S.X0, S.X19, fdOff);
    ]
  @ syscall sysWrite
  @ [
      S.MOVN (S.X9, 3, 0);
      S.CMP_reg (S.X0, S.X9);
      S.B_cond_label (S.EQ, loop);
      S.CMP_imm (S.X0, 0);
      S.B_cond_label (S.LE, finished);
      S.ADD_reg (S.X1, S.X1, S.X0);
      S.SUB_reg (S.X2, S.X2, S.X0);
      S.B_label loop;
      S.Label finished;
      S.MOVZ (S.X9, 0, 0);
      S.STR (S.X9, S.X19, outLenOff);
    ]
  @ restore @ [ S.RET ]

(* X0 = value, X1 = destination: its digits, X1 moved past them. Preserves
   every other register. *)
let genWriteDecimal () =
  let loop = label "write_decimal_loop" in
  let copy = label "write_decimal_copy" in
  let save, restore = saveRegs S.[ X0; X9; X10; X11; X12; X15 ] in
  [ S.Label writeDecimalLabel ]
  @ save
  @ addressOf S.X9 S.X19 (scratchOff + 32)
  @ [ S.MOV_reg (S.X10, S.X9); S.Label loop ]
  @ divideBy S.X12 S.X11 S.X0 10L
  @ [
      S.ADD_imm (S.X11, S.X11, 48);
      S.SUB_imm (S.X9, S.X9, 1);
      S.STRB (S.X11, S.X9, 0);
      S.MOV_reg (S.X0, S.X12);
      S.CBNZ (S.X0, loop);
      S.Label copy;
      S.LDRB_imm (S.X11, S.X9, 0);
      S.STRB (S.X11, S.X1, 0);
      S.ADD_imm (S.X9, S.X9, 1);
      S.ADD_imm (S.X1, S.X1, 1);
      S.CMP_reg (S.X9, S.X10);
      S.B_cond_label (S.LO, copy);
    ]
  @ restore @ [ S.RET ]

(* X0 = value: append its decimal digits. Preserves every register. *)
let genDecimal () =
  let save, restore = saveRegs S.[ X1; X2; X9; X30 ] in
  [ S.Label decimalLabel ] @ save
  @ addressOf S.X1 S.X19 (scratchOff + 64)
  @ [
      S.MOV_reg (S.X9, S.X1);
      S.BL writeDecimalLabel;
      S.SUB_reg (S.X2, S.X1, S.X9);
      S.MOV_reg (S.X1, S.X9);
      S.BL putLabel;
    ]
  @ restore @ [ S.RET ]

(* X0 = value, X3 = width, X1 = destination: the value's last X3 digits,
   zero-padded; X1 moved past them. Preserves every other register. *)
let genPad () =
  let loop = label "pad_loop" in
  let save, restore = saveRegs S.[ X0; X3; X9; X10; X11; X15 ] in
  [ S.Label padLabel ] @ save
  @ [ S.ADD_reg (S.X1, S.X1, S.X3); S.MOV_reg (S.X9, S.X1); S.Label loop ]
  @ divideBy S.X10 S.X11 S.X0 10L
  @ [
      S.ADD_imm (S.X11, S.X11, 48);
      S.SUB_imm (S.X9, S.X9, 1);
      S.STRB (S.X11, S.X9, 0);
      S.MOV_reg (S.X0, S.X10);
      S.SUBS_imm (S.X3, S.X3, 1);
      S.B_cond_label (S.NE, loop);
    ]
  @ restore @ [ S.RET ]

let pad width =
  [ S.STP_pre (S.X3, S.X30, S.SP, -16); S.MOVZ (S.X3, width, 0); S.BL padLabel ]
  @ [ S.LDP_post (S.X3, S.X30, S.SP, 16) ]

(* X0 = ticks: X0 = ns. Preserves every other register. *)
let genNs () =
  let save, restore = saveRegs S.[ X9; X10; X11; X12; X15 ] in
  [ S.Label nsLabel ] @ save
  @ [ S.LDR (S.X9, S.X19, freqOff) ]
  @ [ S.UDIV (S.X10, S.X0, S.X9); S.MSUB (S.X11, S.X10, S.X9, S.X0) ]
  @ imm S.X12 1000000000L
  @ [
      S.MUL (S.X10, S.X10, S.X12);
      S.MUL (S.X11, S.X11, S.X12);
      S.UDIV (S.X11, S.X11, S.X9);
      S.ADD_reg (S.X0, S.X10, S.X11);
    ]
  @ restore @ [ S.RET ]

(* X19 = the area, X0 = the clock at the slice's end. Writes the slice's line
   and makes the counters the new baseline. Clobbers X0-X17 and X20-X26. *)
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
  (* X21 = records, X22 = counters, X23 = previous counters, X24 = left *)
  let startRecords = literal S.X21 blob @ [ S.ADD_imm (S.X21, S.X21, 16) ] in
  let startTables =
    addressOf S.X22 S.X19 tableOff
    @ addressOf S.X23 S.X19 (tableOff + (fnCount * entryBytes))
    @ imm S.X24 (Int64.of_int fnCount)
  in
  (* X11 = text length, X12 = kind *)
  let readHeader =
    [
      S.LDR (S.X11, S.X21, 0);
      S.LSR_imm (S.X12, S.X11, 32);
      S.UXTW (S.X11, S.X11);
    ]
  in
  let nextRecord =
    [
      S.ADD_reg (S.X21, S.X21, S.X11);
      S.ADD_imm (S.X21, S.X21, 8);
      S.ADD_imm (S.X22, S.X22, entryBytes);
      S.ADD_imm (S.X23, S.X23, entryBytes);
      S.SUB_imm (S.X24, S.X24, 1);
    ]
  in
  let delta offset =
    [
      S.LDR (S.X0, S.X22, offset);
      S.LDR (S.X9, S.X23, offset);
      S.SUB_reg (S.X0, S.X0, S.X9);
    ]
  in
  [
    S.Label sliceLabel;
    S.STP_pre (S.X17, S.X30, S.SP, -16);
    S.LDR (S.X9, S.X19, lastClockOff);
    S.SUB_reg (S.X9, S.X0, S.X9);
    S.STR (S.X0, S.X19, lastClockOff);
    S.STR (S.X9, S.X19, sliceTicksOff);
    S.LDR (S.X0, S.X19, allocOff);
    S.LDR (S.X9, S.X19, lastAllocOff);
    S.SUB_reg (S.X9, S.X0, S.X9);
    S.STR (S.X0, S.X19, lastAllocOff);
    S.STR (S.X9, S.X19, sliceAllocOff);
    (* pass 1: frames (X25), builtin calls (X26), package calls (X20) *)
    S.MOVZ (S.X25, 0, 0);
    S.MOVZ (S.X26, 0, 0);
    S.MOVZ (S.X20, 0, 0);
  ]
  @ startRecords @ startTables
  @ [ S.Label pass1; S.CBZ (S.X24, pass1Done) ]
  @ delta 0 @ readHeader
  @ [
      S.ADD_reg (S.X25, S.X25, S.X0);
      S.CMP_imm (S.X12, 1);
      S.B_cond_label (S.EQ, pass1Builtin);
      S.B_cond_label (S.GT, pass1Next);
      S.ADD_reg (S.X20, S.X20, S.X0);
      S.B_label pass1Next;
      S.Label pass1Builtin;
      S.ADD_reg (S.X26, S.X26, S.X0);
      S.Label pass1Next;
    ]
  @ nextRecord
  @ [ S.B_label pass1; S.Label pass1Done ]
  @ putLiteral {|{"kind":"slice","index":|}
  @ [
      S.LDR (S.X0, S.X19, indexOff);
      S.BL decimalLabel;
      S.ADD_imm (S.X0, S.X0, 1);
      S.STR (S.X0, S.X19, indexOff);
    ]
  @ putLiteral {|,"input":"|}
  @ [
      S.LDR (S.X1, S.X19, inputOff);
      S.LDR (S.X2, S.X1, 8);
      S.ADD_imm (S.X1, S.X1, 16);
      S.BL putLabel;
    ]
  @ putLiteral {|","wallMs":|}
  @ [ S.LDR (S.X0, S.X19, sliceTicksOff); S.BL nsLabel ]
  @ divideBy S.X10 S.X11 S.X0 1000000L
  @ [ S.MOV_reg (S.X0, S.X10); S.BL decimalLabel ]
  @ putLiteral "."
  @ divideBy S.X0 S.X10 S.X11 1000L
  @ addressOf S.X1 S.X19 (scratchOff + 128)
  @ [ S.MOV_reg (S.X9, S.X1) ]
  @ pad 3
  @ [ S.MOV_reg (S.X1, S.X9); S.MOVZ (S.X2, 3, 0); S.BL putLabel ]
  @ putLiteral {|,"instructions":0,"frames":|}
  @ putDecimal S.X25
  @ putLiteral {|,"builtinCalls":|}
  @ putDecimal S.X26
  @ putLiteral {|,"packageCalls":|}
  @ putDecimal S.X20
  @ putLiteral {|,"allocBytes":|}
  @ [ S.LDR (S.X0, S.X19, sliceAllocOff); S.BL decimalLabel ]
  @ putLiteral {|,"fns":[|}
  (* pass 2: a row per fn that was called in this slice; X25 = a row is out *)
  @ [ S.MOVZ (S.X25, 0, 0) ]
  @ startRecords @ startTables
  @ [ S.Label pass2; S.CBZ (S.X24, pass2Done) ]
  @ delta 0 @ readHeader
  @ [
      S.CBZ (S.X0, pass2Copy);
      S.CMP_imm (S.X12, 2);
      S.B_cond_label (S.EQ, pass2Copy);
      S.CBZ (S.X25, pass2NoComma);
    ]
  @ putLiteral ","
  @ [
      S.Label pass2NoComma;
      S.MOVZ (S.X25, 1, 0);
      S.ADD_imm (S.X1, S.X21, 8);
      S.MOV_reg (S.X2, S.X11);
      S.BL putLabel;
      S.BL decimalLabel;
    ]
  @ putLiteral {|,"ns":|} @ delta 8
  @ [
      S.BL nsLabel;
      S.BL decimalLabel;
      S.CMP_imm (S.X12, 1);
      S.B_cond_label (S.NE, pass2Close);
    ]
  @ putLiteral {|,"allocBytes":|}
  @ delta 16
  @ [ S.BL decimalLabel; S.Label pass2Close ]
  @ putLiteral "}" @ [ S.Label pass2Copy ]
  @ List.concat_map
      (fun offset ->
        [ S.LDR (S.X0, S.X22, offset); S.STR (S.X0, S.X23, offset) ])
      [ 0; 8; 16 ]
  @ nextRecord
  @ [ S.B_label pass2; S.Label pass2Done ]
  @ putLiteral "]}\n"
  @ [ S.BL flushLabel; S.LDP_post (S.X17, S.X30, S.SP, 16); S.RET ]

(* X16 = the input name literal. A fn that reads input was called: the slice
   so far ends, and the next is named after this read. Writing the slice is
   left out of the clock, as a wait is. *)
let genInput () =
  let save, restore = saveRegs everyRegister in
  [ S.Label inputLabel ] @ save @ loadArea S.X19
  @ [
      S.MRS_CNTVCT S.X0;
      S.STR (S.X0, S.X19, inputStartOff);
      S.LDR (S.X9, S.X19, waitedOff);
      S.SUB_reg (S.X0, S.X0, S.X9);
      S.BL sliceLabel;
      (* the caller's X16, from where the save put it *)
      S.LDR (S.X16, S.SP, 8 * 16);
      S.STR (S.X16, S.X19, inputOff);
      S.MRS_CNTVCT S.X0;
      S.LDR (S.X9, S.X19, inputStartOff);
      S.SUB_reg (S.X0, S.X0, S.X9);
      S.LDR (S.X9, S.X19, waitedOff);
      S.ADD_reg (S.X0, S.X0, S.X9);
      S.STR (S.X0, S.X19, waitedOff);
    ]
  @ restore @ [ S.RET ]

(* Around a read of stdin: the time it blocks is left out of the clock. *)
let genRead () =
  let notWaiting = label "read_end_skip" in
  let save, restore = saveRegs S.[ X9; X10; X11; X12 ] in
  [ S.Label readBeginLabel ] @ save @ loadArea S.X9
  @ [ S.MRS_CNTVCT S.X10; S.STR (S.X10, S.X9, waitStartOff) ]
  @ restore
  @ [ S.RET; S.Label readEndLabel ]
  @ save @ loadArea S.X9
  @ [
      S.LDR (S.X10, S.X9, waitStartOff);
      S.CBZ (S.X10, notWaiting);
      S.MRS_CNTVCT S.X11;
      S.SUB_reg (S.X11, S.X11, S.X10);
      S.LDR (S.X12, S.X9, waitedOff);
      S.ADD_reg (S.X11, S.X11, S.X12);
      S.STR (S.X11, S.X9, waitedOff);
      S.MOVZ (S.X10, 0, 0);
      S.STR (S.X10, S.X9, waitStartOff);
      S.Label notWaiting;
    ]
  @ restore @ [ S.RET ]

let writeStderr = [ S.MOVZ (S.X0, 2, 0) ] @ syscall sysWrite

let writeLiteral text =
  literal S.X1 text
  @ [ S.LDR (S.X2, S.X1, 8); S.ADD_imm (S.X1, S.X1, 16) ]
  @ writeStderr

(* End the run: charge the calls still open, close the last slice, close the
   file and name it on stderr. Preserves every register. *)
let genFinish (fnCount : int) =
  let finished = label "finish_done" in
  let openLoop = label "finish_open" in
  let openDone = label "finish_open_done" in
  let failed = label "finish_failed" in
  let report = label "finish_report" in
  let save, restore = saveRegs everyRegister in
  [ S.Label finishLabel ] @ save @ loadArea S.X19
  @ [
      S.LDR (S.X0, S.X19, doneOff);
      S.CBNZ (S.X0, finished);
      S.MOVZ (S.X0, 1, 0);
      S.STR (S.X0, S.X19, doneOff);
      S.MRS_CNTVCT S.X20;
      S.LDR (S.X9, S.X19, waitedOff);
      S.SUB_reg (S.X20, S.X20, S.X9);
      S.LDR (S.X21, S.X19, allocOff);
    ]
  @ addressOf S.X22 S.X19 (shadowOffset fnCount)
  @ [
      S.LDR (S.X23, S.X19, sspOff);
      S.Label openLoop;
      S.CMP_reg (S.X22, S.X23);
      S.B_cond_label (S.HS, openDone);
      S.LDR (S.X12, S.X22, 0);
      S.LDR (S.X9, S.X22, 8);
      S.SUB_reg (S.X10, S.X20, S.X9);
      S.LDR (S.X9, S.X22, 16);
      S.SUB_reg (S.X11, S.X21, S.X9);
      S.MOVZ (S.X13, 1, 0);
    ]
  @ countInto
  @ [
      S.ADD_imm (S.X22, S.X22, entryBytes);
      S.B_label openLoop;
      S.Label openDone;
      S.MOV_reg (S.X0, S.X20);
      S.BL sliceLabel;
      S.BL flushLabel;
      S.LDR (S.X0, S.X19, fdOff);
    ]
  @ syscall sysClose
  @ [
      S.LDR (S.X0, S.X19, fdOff);
      S.CMP_imm (S.X0, 0);
      S.B_cond_label (S.LT, failed);
    ]
  @ writeLiteral "profile  "
  @ [ S.B_label report; S.Label failed ]
  @ writeLiteral "error: could not write the profile "
  @ [ S.Label report ]
  @ addressOf S.X1 S.X19 pathOff
  @ [ S.LDR (S.X2, S.X19, pathLenOff) ]
  @ writeStderr @ writeLiteral "\n" @ [ S.Label finished ] @ restore @ [ S.RET ]

(* Civil date from days since 1970-01-01 (Howard Hinnant's days_from_civil
   inverse). X0 = days in; X20 = year, X21 = month, X22 = day out. Clobbers
   X0 and X9-X15. *)
let civilFromDays =
  let marchOrLater = label "civil_march" in
  let yearDone = label "civil_year" in
  let mulBy dest src k = imm S.X15 k @ [ S.MUL (dest, src, S.X15) ] in
  let divBy dest src k = imm S.X15 k @ [ S.UDIV (dest, src, S.X15) ] in
  imm S.X9 719468L
  @ [ S.ADD_reg (S.X0, S.X0, S.X9) ]
  (* X10 = era, X11 = doe *)
  @ divideBy S.X10 S.X11 S.X0 146097L
  (* yoe = (doe - doe/1460 + doe/36524 - doe/146096) / 365 -> X12 *)
  @ divBy S.X9 S.X11 1460L
  @ [ S.SUB_reg (S.X12, S.X11, S.X9) ]
  @ divBy S.X9 S.X11 36524L
  @ [ S.ADD_reg (S.X12, S.X12, S.X9) ]
  @ divBy S.X9 S.X11 146096L
  @ [ S.SUB_reg (S.X12, S.X12, S.X9) ]
  @ divBy S.X12 S.X12 365L
  (* year = yoe + era*400 -> X20 *)
  @ mulBy S.X20 S.X10 400L
  @ [ S.ADD_reg (S.X20, S.X20, S.X12) ]
  (* doy = doe - (365*yoe + yoe/4 - yoe/100) -> X13 *)
  @ mulBy S.X13 S.X12 365L
  @ divBy S.X9 S.X12 4L
  @ [ S.ADD_reg (S.X13, S.X13, S.X9) ]
  @ divBy S.X9 S.X12 100L
  @ [ S.SUB_reg (S.X13, S.X13, S.X9); S.SUB_reg (S.X13, S.X11, S.X13) ]
  (* mp = (5*doy + 2)/153 -> X14 *)
  @ mulBy S.X14 S.X13 5L
  @ [ S.ADD_imm (S.X14, S.X14, 2) ]
  @ divBy S.X14 S.X14 153L
  (* day = doy - (153*mp + 2)/5 + 1 -> X22 *)
  @ mulBy S.X9 S.X14 153L
  @ [ S.ADD_imm (S.X9, S.X9, 2) ]
  @ divBy S.X9 S.X9 5L
  @ [ S.SUB_reg (S.X22, S.X13, S.X9); S.ADD_imm (S.X22, S.X22, 1) ]
  (* month = mp < 10 ? mp + 3 : mp - 9 -> X21; year += month <= 2 *)
  @ [
      S.CMP_imm (S.X14, 10);
      S.B_cond_label (S.LT, marchOrLater);
      S.SUB_imm (S.X21, S.X14, 9);
      S.B_label yearDone;
      S.Label marchOrLater;
      S.ADD_imm (S.X21, S.X14, 3);
      S.Label yearDone;
      S.CMP_imm (S.X21, 2);
      S.CSET (S.X9, S.LS);
      S.ADD_reg (S.X20, S.X20, S.X9);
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

(* Map the area, keep its address in the X27 table, open the profile file and
   write the run line. Runs in _start after heap set-up; X29's chain ends at
   the root frame, just below argc and argv. *)
let genStart fnCount (directory : string) (commit : string) =
  let retry = label "start_map" in
  let mapped = label "start_mapped" in
  let rootLoop = label "start_root" in
  let rootDone = label "start_root_done" in
  let argLoop = label "start_arg" in
  let argDone = label "start_args_done" in
  let firstArg = label "start_first_arg" in
  let charLoop = label "start_char" in
  let charNext = label "start_char_next" in
  let charPlain = label "start_char_plain" in
  let charEscape = label "start_char_escape" in
  let charControl = label "start_char_control" in
  let charDone = label "start_char_done" in
  let hexDigit = label "start_hex_digit" in
  let freqKnown = label "start_freq_known" in
  let directory =
    if String.length directory > 1 && String.ends_with ~suffix:"/" directory
    then String.sub directory 0 (String.length directory - 1)
    else directory
  in
  let copyCount = ref 0 in
  (* append a literal's bytes at X1 *)
  let copyLiteral text =
    incr copyCount;
    let loop = label (Printf.sprintf "copy_%d" !copyCount) in
    let finished = label (Printf.sprintf "copy_%d_done" !copyCount) in
    literal S.X9 text
    @ [
        S.LDR (S.X10, S.X9, 8);
        S.ADD_imm (S.X9, S.X9, 16);
        S.Label loop;
        S.CBZ (S.X10, finished);
        S.LDRB_imm (S.X11, S.X9, 0);
        S.STRB (S.X11, S.X1, 0);
        S.ADD_imm (S.X9, S.X9, 1);
        S.ADD_imm (S.X1, S.X1, 1);
        S.SUB_imm (S.X10, S.X10, 1);
        S.B_label loop;
        S.Label finished;
      ]
  in
  let putByte byte =
    [
      S.MOVZ (S.X9, byte, 0); S.STRB (S.X9, S.X1, 0); S.ADD_imm (S.X1, S.X1, 1);
    ]
  in
  let mkdirs =
    directoryPrefixes directory
    |> List.concat_map (fun prefix ->
        [ S.MOVN (S.X0, 99, 0) ]
        @ literal S.X1 (prefix ^ "\000")
        @ [ S.ADD_imm (S.X1, S.X1, 16); S.MOVZ (S.X2, 0o755, 0) ]
        @ syscall sysMkdirat)
  in
  (* Scratch words for the wall-clock time. *)
  let seconds = scratchOff + 192 in
  let nanoseconds = scratchOff + 200 in
  let year = scratchOff + 208 in
  let month = scratchOff + 216 in
  let day = scratchOff + 224 in
  let secondOfDay = scratchOff + 232 in
  let field offset width = [ S.LDR (S.X0, S.X19, offset) ] @ pad width in
  let timeOfDay separator =
    let sep =
      match separator with Some c -> putByte (Char.code c) | None -> []
    in
    [ S.LDR (S.X12, S.X19, secondOfDay) ]
    @ divideBy S.X0 S.X13 S.X12 3600L
    @ pad 2 @ sep
    @ divideBy S.X0 S.X13 S.X13 60L
    @ pad 2 @ sep
    @ [ S.MOV_reg (S.X0, S.X13) ]
    @ pad 2
  in
  let save, restore = saveRegs everyRegister in
  [ S.Label startLabel ] @ save @ imm S.X20 requestBytes
  @ [
      S.Label retry;
      S.MOVZ (S.X0, 0, 0);
      S.MOV_reg (S.X1, S.X20);
      S.MOVZ (S.X2, 3, 0);
    ]
  @ [ S.MOVZ (S.X3, 0x4022, 0); S.MOVN (S.X4, 0, 0); S.MOVZ (S.X5, 0, 0) ]
  @ syscall sysMmap
  @ [
      S.MOVN (S.X9, 4095, 0);
      S.CMP_reg (S.X0, S.X9);
      S.B_cond_label (S.LS, mapped);
      S.LSR_imm (S.X20, S.X20, 1);
      S.MOVZ (S.X9, 0x100, 16);
      S.CMP_reg (S.X20, S.X9);
      S.B_cond_label (S.HS, retry);
    ]
  @ writeLiteral "Out of memory for the profile\n"
  @ [ S.MOVZ (S.X0, 1, 0) ]
  @ syscall sysExit
  @ [
      S.Label mapped;
      S.MOV_reg (S.X19, S.X0);
      S.STR (S.X19, S.X27, profileAreaOffset);
    ]
  @ addressOf S.X0 S.X19 (shadowOffset fnCount)
  @ [
      S.STR (S.X0, S.X19, sspOff);
      S.ADD_reg (S.X0, S.X19, S.X20);
      S.SUB_imm (S.X0, S.X0, entryBytes);
      S.STR (S.X0, S.X19, ssEndOff);
      S.MOVN (S.X0, 0, 0);
      S.STR (S.X0, S.X19, fdOff);
    ]
  @ literal S.X0 ""
  @ [
      S.STR (S.X0, S.X19, inputOff); S.MRS_CNTFRQ S.X0; S.CBNZ (S.X0, freqKnown);
    ]
  @ imm S.X0 1000000000L
  @ [
      S.Label freqKnown;
      S.STR (S.X0, S.X19, freqOff);
      (* clock_gettime(CLOCK_REALTIME) *)
      S.MOVZ (S.X0, 0, 0);
    ]
  @ addressOf S.X1 S.X19 seconds
  @ syscall sysClockGettime
  @ [ S.LDR (S.X12, S.X19, seconds) ]
  @ divideBy S.X0 S.X13 S.X12 86400L
  @ [ S.STR (S.X13, S.X19, secondOfDay) ]
  @ civilFromDays
  @ [
      S.STR (S.X20, S.X19, year);
      S.STR (S.X21, S.X19, month);
      S.STR (S.X22, S.X19, day);
    ]
  (* the file: <directory>/<yyyyMMdd-HHmmss>-<pid>.jsonl *)
  @ mkdirs
  @ addressOf S.X1 S.X19 pathOff
  @ copyLiteral (directory ^ "/")
  @ field year 4 @ field month 2 @ field day 2
  @ putByte (Char.code '-')
  @ timeOfDay None
  @ putByte (Char.code '-')
  @ [ S.MOV_reg (S.X20, S.X1) ]
  @ syscall sysGetpid
  @ [ S.MOV_reg (S.X1, S.X20); S.BL writeDecimalLabel ]
  @ copyLiteral ".jsonl"
  @ addressOf S.X9 S.X19 pathOff
  @ [ S.SUB_reg (S.X9, S.X1, S.X9); S.STR (S.X9, S.X19, pathLenOff) ]
  @ putByte 0
  (* openat(AT_FDCWD, path, O_WRONLY|O_CREAT|O_TRUNC|O_CLOEXEC, 0644) *)
  @ [ S.MOVN (S.X0, 99, 0) ]
  @ addressOf S.X1 S.X19 pathOff
  @ imm S.X2 0x80241L
  @ [ S.MOVZ (S.X3, 0o644, 0) ]
  @ syscall sysOpenat
  @ [ S.STR (S.X0, S.X19, fdOff) ]
  (* the run line; X21 = argv, X22 = argc *)
  @ putLiteral {|{"kind":"run","command":"|}
  @ [
      S.MOV_reg (S.X9, S.X29);
      S.Label rootLoop;
      S.LDR (S.X10, S.X9, 0);
      S.CBZ (S.X10, rootDone);
      S.MOV_reg (S.X9, S.X10);
      S.B_label rootLoop;
      S.Label rootDone;
      S.LDR (S.X22, S.X9, 16);
      S.ADD_imm (S.X21, S.X9, 24);
      S.MOVZ (S.X20, 0, 0);
      S.Label argLoop;
      S.CMP_reg (S.X20, S.X22);
      S.B_cond_label (S.GE, argDone);
      S.CBZ (S.X20, firstArg);
    ]
  @ putLiteral " "
  @ [
      S.Label firstArg;
      S.LDR (S.X23, S.X21, 0);
      S.Label charLoop;
      S.LDRB_imm (S.X0, S.X23, 0);
      S.CBZ (S.X0, charDone);
      S.CMP_imm (S.X0, 0x20);
      S.B_cond_label (S.LO, charControl);
      S.CMP_imm (S.X0, 0x22);
      S.B_cond_label (S.EQ, charEscape);
      S.CMP_imm (S.X0, 0x5C);
      S.B_cond_label (S.NE, charPlain);
      S.Label charEscape;
    ]
  @ putLiteral "\\"
  @ [
      S.Label charPlain;
      S.MOV_reg (S.X1, S.X23);
      S.MOVZ (S.X2, 1, 0);
      S.BL putLabel;
      S.B_label charNext;
      S.Label charControl;
    ]
  @ putLiteral "\\u00"
  @ addressOf S.X1 S.X19 (scratchOff + 128)
  @ [
      S.LSR_imm (S.X9, S.X0, 4);
      S.ADD_imm (S.X9, S.X9, 48);
      S.STRB (S.X9, S.X1, 0);
      S.AND_imm (S.X9, S.X0, 15L);
      S.CMP_imm (S.X9, 10);
      S.B_cond_label (S.LT, hexDigit);
      S.ADD_imm (S.X9, S.X9, 39);
      S.Label hexDigit;
      S.ADD_imm (S.X9, S.X9, 48);
      S.STRB (S.X9, S.X1, 1);
      S.MOVZ (S.X2, 2, 0);
      S.BL putLabel;
      S.Label charNext;
      S.ADD_imm (S.X23, S.X23, 1);
      S.B_label charLoop;
      S.Label charDone;
      S.ADD_imm (S.X21, S.X21, 8);
      S.ADD_imm (S.X20, S.X20, 1);
      S.B_label argLoop;
      S.Label argDone;
    ]
  @ putLiteral
      (Printf.sprintf {|","build":"compiled","commit":"%s","started":"|}
         (ProfiledFns.jsonEscape commit))
  @ addressOf S.X1 S.X19 (scratchOff + 128)
  @ [ S.MOV_reg (S.X24, S.X1) ]
  @ field year 4
  @ putByte (Char.code '-')
  @ field month 2
  @ putByte (Char.code '-')
  @ field day 2
  @ putByte (Char.code 'T')
  @ timeOfDay (Some ':')
  @ putByte (Char.code '.')
  @ [ S.LDR (S.X12, S.X19, nanoseconds) ]
  @ divideBy S.X0 S.X13 S.X12 100L
  @ pad 7
  @ putByte (Char.code 'Z')
  @ [ S.SUB_reg (S.X2, S.X1, S.X24); S.MOV_reg (S.X1, S.X24); S.BL putLabel ]
  @ putLiteral "\"}\n" @ [ S.BL flushLabel ]
  (* the first slice starts once the profile is set up *)
  @ [ S.MRS_CNTVCT S.X0; S.STR (S.X0, S.X19, lastClockOff) ]
  @ restore @ [ S.RET ]

(* Every routine a profiled executable calls. [fns] is in id order. *)
let genRuntime ~directory ~commit (fns : ProfiledFns.fnInfo list) =
  let blob = ProfiledFns.namesBlob fns in
  let fnCount = List.length fns in
  genEnter () @ genExit () @ genPut () @ genFlush () @ genWriteDecimal ()
  @ genDecimal () @ genPad () @ genNs () @ genSlice fnCount blob @ genInput ()
  @ genRead () @ genFinish fnCount
  @ genStart fnCount directory commit
