(* ARMv7Emit.ml - Translate a generated ARM64 program to A32 and write a
   static 32-bit ARM (EABI5, hard-float) Linux ELF executable.

   File layout: [ELF header][2 program headers][A32 code][float pool]
   [string pool]. The first segment (R+X) maps the file; the second (R+W)
   is .bss holding the ARM64 register file and the leak counter, on its own
   64 KiB-aligned pages so writes never touch code pages. *)
[@@@warning "-4"]

module S = Symbolic
module A = ARMv7
module T = ARMv7Translate
module IntSet = Set.Make (Int)
module StringSet = Set.Make (String)

let baseAddress = 0x10000
let headerSize = 52 + (2 * 32)
let codeAddress = baseAddress + headerSize
let registerFileBytes = 256
let leakCounterOffset = registerFileBytes
let bssBytes = registerFileBytes + 64
let align value alignment = (value + alignment - 1) land lnot (alignment - 1)
let startLabel = "__armv7_start"
let arm64EntryLabel = "__armv7_arm64_entry"

(* Unsigned 64-bit division (r0:r1) / (r2:r3) -> r0:r1; zero divisors
   give zero as on ARM64. Shift-subtract over only the quotient's possible
   bits. Preserves r9-r11. *)
let udivHelper =
  let l name = "__armv7_udiv64_" ^ name in
  let clz64 lo dest =
    [
      A.dpImm A.opCmp 0 (lo + 1) 0;
      A.clz ~c:A.ne dest (lo + 1);
      A.clz ~c:A.eq dest lo;
      A.dpImm ~c:A.eq A.opAdd dest dest 32;
    ]
  in
  [
    A.Label T.udivLabel;
    A.dpReg ~s:true A.opOrr 4 2 3;
    A.b ~c:A.eq (l "zero");
    A.dpReg ~s:true A.opOrr 4 1 3;
    A.b ~c:A.ne (l "wide");
    A.udiv 0 0 2;
    A.movImm 1 0;
    A.bx 14;
    A.Label (l "zero");
    A.movImm 0 0;
    A.movImm 1 0;
    A.bx 14;
    A.Label (l "wide");
    A.dpReg A.opCmp 0 0 2;
    A.dpReg ~s:true A.opSbc 4 1 3;
    A.b ~c:A.cc (l "zero");
  ]
  @ clz64 2 4 @ clz64 0 5
  @ [ A.dpReg A.opSub 8 4 5 ]
  @ T.shiftLeft 2 3 8 6
  @ [
      A.movImm 4 0;
      A.movImm 5 0;
      A.dpImm A.opAdd 8 8 1;
      A.Label (l "loop");
      A.dpReg ~s:true A.opAdd 4 4 4;
      A.dpReg A.opAdc 5 5 5;
      A.dpReg ~s:true A.opSub 6 0 2;
      A.dpReg ~s:true A.opSbc 7 1 3;
      A.movReg ~c:A.cs 0 6;
      A.movReg ~c:A.cs 1 7;
      A.dpImm ~c:A.cs A.opOrr 4 4 1;
      A.dpReg ~s:true A.opMov 3 0 3 ~shift:A.lsr_ ~amount:1;
      A.dpReg A.opMov 2 0 2 ~shift:3 ~amount:0;
      A.dpImm ~s:true A.opSub 8 8 1;
      A.b ~c:A.ne (l "loop");
      A.movReg 0 4;
      A.movReg 1 5;
      A.bx 14;
    ]

let negate lo =
  [ A.dpImm ~s:true A.opRsb lo lo 0; A.dpImm A.opRsc (lo + 1) (lo + 1) 0 ]

let sdivHelper =
  let l name = "__armv7_sdiv64_" ^ name in
  [
    A.Label T.sdivLabel;
    A.dpReg A.opEor 12 1 3;
    A.push [ 12; 14 ];
    A.dpImm A.opTst 0 1 0x80000000;
    A.b ~c:A.eq (l "a");
  ]
  @ negate 0
  @ [ A.Label (l "a"); A.dpImm A.opTst 0 3 0x80000000; A.b ~c:A.eq (l "b") ]
  @ negate 2
  @ [
      A.Label (l "b");
      A.bl T.udivLabel;
      A.pop [ 12; 14 ];
      A.dpImm A.opTst 0 12 0x80000000;
      A.b ~c:A.eq (l "done");
    ]
  @ negate 0
  @ [ A.Label (l "done"); A.bx 14 ]

(* CLOCK_MONOTONIC in nanoseconds -> r0:r1, standing in for CNTVCT_EL0. *)
let clockHelper =
  [
    A.Label T.clockLabel;
    A.push [ 7; 14 ];
    A.dpImm A.opSub 13 13 16;
    A.movImm 0 1;
    A.movReg 1 13;
  ]
  @ A.loadConst 7 403
  @ [ A.svc; A.ldr 0 13 0; A.ldr 1 13 4; A.ldr 2 13 8 ]
  @ A.loadConst 3 1_000_000_000
  @ [
      A.umull 4 5 0 3;
      A.mla 5 1 3 5;
      A.dpReg ~s:true A.opAdd 0 4 2;
      A.dpImm A.opAdc 1 5 0;
      A.dpImm A.opAdd 13 13 16;
      A.pop [ 7; 15 ];
    ]

(* SIGSEGV on the signal stack: a fault in the guard above the signal stack is
   a stack overflow, reported as on ARM64. Any other fault returns, and repeats
   under the default action. *)
let stackFaultHelper =
  let message = ProcessStack.overflowMessage in
  let padded =
    message ^ String.make (3 - ((String.length message + 3) mod 4)) '\000'
  in
  let words =
    List.init
      (String.length padded / 4)
      (fun i ->
        A.Word
          (List.fold_left
             (fun word b -> (word lsl 8) lor Char.code padded.[(4 * i) + b])
             0 [ 3; 2; 1; 0 ]))
  in
  let messageLabel = T.stackFaultLabel ^ "_message" in
  [
    A.Label T.stackFaultLabel;
    A.ldr 4 1 12;
    A.dpImm A.opSub 13 13 16;
    A.movImm 0 0;
    A.movReg 1 13;
  ]
  @ A.loadConst 7 186
  @ [
      A.svc;
      A.ldr 5 13 0;
      A.ldr 6 13 8;
      A.dpImm A.opAdd 13 13 16;
      A.dpReg A.opAdd 5 5 6;
      A.dpReg A.opSub 4 4 5;
    ]
  @ A.loadConst 5 ProcessStack.guardBytes
  @ [
      A.dpReg A.opCmp 0 4 5;
      A.b ~c:A.cc (T.stackFaultLabel ^ "_overflow");
      A.bx 14;
      A.Label (T.stackFaultLabel ^ "_overflow");
      A.movImm 0 2;
      A.Address (1, A.Code messageLabel, A.Full);
    ]
  @ A.loadConst 2 (String.length message)
  @ A.loadConst 7 4
  @ [ A.svc; A.movImm 0 1 ]
  @ A.loadConst 7 248
  @ [ A.svc; A.Label messageLabel ]
  @ words

(* Signed int64 (r0:r1) -> double bits (r0:r1): hi * 2^32 + lo rounds once. *)
let intToFloatHelper =
  [
    A.Label T.intToFloatLabel;
    A.vpushD 0;
    A.vpushD 1;
    A.vmovToS 0 1;
    A.vcvtF64S32 1 0;
    A.movImm 2 0;
  ]
  @ A.loadConst 3 0x41F00000
  @ [
      A.vmovToD 0 2 3;
      A.vmul 1 1 0;
      A.vmovToS 0 0;
      A.vcvtF64U32 0 0;
      A.vadd 0 1 0;
      A.vmovFromD 0 1 0;
      A.vpopD 1;
      A.vpopD 0;
      A.bx 14;
    ]

(* Double bits (r0:r1) -> int64 truncated toward zero; NaN gives 0 and
   out-of-range values saturate, as FCVTZS does. *)
let floatToIntHelper =
  let l name = "__armv7_float_to_int_" ^ name in
  [ A.Label T.floatToIntLabel; A.ubfx 2 1 20 11 ]
  @ A.loadConst 3 0x7FF
  @ [ A.dpReg A.opCmp 0 2 3; A.b ~c:A.eq (l "special") ]
  @ A.loadConst 3 1023
  @ [
      A.dpReg ~s:true A.opSub 2 2 3;
      A.b ~c:A.lt (l "zero");
      A.dpImm A.opCmp 0 2 63;
      A.b ~c:0xA (l "saturate");
      A.ubfx 5 1 0 20;
      A.dpImm A.opOrr 5 5 0x100000;
      A.movReg 4 0;
      A.dpImm ~s:true A.opSub 3 2 52;
      A.b ~c:A.mi (l "right");
    ]
  @ T.shiftLeft 4 5 3 6
  @ [ A.b (l "sign"); A.Label (l "right"); A.dpImm A.opRsb 3 3 0 ]
  @ T.shiftRight ~arithmetic:false 4 5 3 6
  @ [
      A.Label (l "sign"); A.dpImm A.opTst 0 1 0x80000000; A.b ~c:A.eq (l "done");
    ]
  @ negate 4
  @ [
      A.Label (l "done");
      A.movReg 0 4;
      A.movReg 1 5;
      A.bx 14;
      A.Label (l "special");
      A.ubfx 2 1 0 20;
      A.dpReg ~s:true A.opOrr 2 2 0;
      A.b ~c:A.ne (l "zero");
      A.Label (l "saturate");
      A.movImm 0 0;
      A.dpImm A.opTst 0 1 0x80000000;
      A.movImm ~c:A.ne 1 0x80000000;
      A.mvnImm ~c:A.eq 0 0;
      A.mvnImm ~c:A.eq 1 0x80000000;
      A.bx 14;
      A.Label (l "zero");
      A.movImm 0 0;
      A.movImm 1 0;
      A.bx 14;
    ]

(* Copy the kernel's 32-bit argc/argv/envp block into the ARM64 layout
   (eight bytes per entry) below the original stack and enter the ARM64
   program with SP pointing at it. *)
let startup =
  let l name = "__armv7_start_" ^ name in
  [
    A.Label startLabel;
    A.Address (T.rf, A.Bss 0, A.Full);
    A.movImm T.flags 0;
    A.movReg 0 13;
    A.ldr 1 0 0;
    A.dpImm A.opAdd 2 0 8;
    A.dpReg A.opAdd 2 2 1 ~shift:A.lsl_ ~amount:2;
    A.movImm 3 0;
    A.Label (l "env");
    A.dpReg A.opAdd 5 2 3 ~shift:A.lsl_ ~amount:2;
    A.ldr 4 5 0;
    A.dpImm A.opCmp 0 4 0;
    A.dpImm ~c:A.ne A.opAdd 3 3 1;
    A.b ~c:A.ne (l "env");
    A.dpReg A.opAdd 4 1 3;
    A.dpImm A.opAdd 4 4 3;
    A.dpReg A.opSub 5 0 4 ~shift:A.lsl_ ~amount:3;
    A.dpImm A.opSub 5 5 16;
    A.dpImm A.opBic 5 5 15;
    A.movImm 6 0;
    A.movImm 9 0;
    A.Label (l "copy");
    A.dpReg A.opAdd 8 0 6 ~shift:A.lsl_ ~amount:2;
    A.ldr 7 8 0;
    A.dpReg A.opAdd 8 5 6 ~shift:A.lsl_ ~amount:3;
    A.str 7 8 0;
    A.str 9 8 4;
    A.dpImm A.opAdd 6 6 1;
    A.dpReg A.opCmp 0 6 4;
    A.b ~c:A.lt (l "copy");
    A.movReg T.spReg 5;
    A.dpImm A.opSub 13 5 0x10000;
    A.b arm64EntryLabel;
  ]

let isWordInstr = function S.Label _ -> false | _ -> true

let offsetBranch = function
  | S.B offset
  | S.B_cond (_, offset)
  | S.CBZ_offset (_, offset)
  | S.CBNZ_offset (_, offset)
  | S.TBZ (_, _, offset)
  | S.TBNZ (_, _, offset) ->
      Some offset
  | _ -> None

(* A register-file access [ldrd/strd rt, [r11, #offset]]: (load, rt, offset). *)
let registerFileAccess word =
  if word land 0xFF7F0000 = 0xE14B0000 && word land 0xD0 = 0xD0 then
    Some
      ( word land 0x20 = 0,
        (word lsr 12) land 0xF,
        (((word lsr 8) land 0xF) lsl 4) lor (word land 0xF) )
  else None

(* A value stored to a register slot and reloaded by the next instruction
   is still in the registers that stored it. *)
let forwardStores items =
  let rec go acc = function
    | (A.Word stored as store) :: A.Word loaded :: rest -> (
        match (registerFileAccess stored, registerFileAccess loaded) with
        | Some (false, from, slot), Some (true, into, slot') when slot = slot'
          ->
            let moves =
              if from = into then []
              else [ A.movReg into from; A.movReg (into + 1) (from + 1) ]
            in
            go (List.rev_append moves (store :: acc)) rest
        | _ -> go (store :: acc) (A.Word loaded :: rest))
    | item :: rest -> go (item :: acc) rest
    | [] -> List.rev acc
  in
  go [] items

let usesFlags = function
  | S.B_cond_label _ | S.B_cond _ | S.CSEL _ | S.CSET _ -> true
  | _ -> false

(* The first instruction executed after skipping labels. *)
let rec nextInstr = function
  | S.Label _ :: rest -> nextInstr rest
  | instr :: _ -> Some instr
  | [] -> None

let translateProgram data instructions =
  let targets, _ =
    List.fold_left
      (fun (targets, word) instr ->
        let targets =
          match offsetBranch instr with
          | Some offset -> IntSet.add (word + offset) targets
          | None -> targets
        in
        (targets, if isWordInstr instr then word + 1 else word))
      (IntSet.empty, 0) instructions
  in
  (* Labels and word indices whose first instruction reads the flags. *)
  let flagLabels, flagWords, _ =
    let rec scan labels words word = function
      | [] -> (labels, words, word)
      | S.Label name :: rest ->
          let labels =
            match nextInstr rest with
            | Some next when usesFlags next -> StringSet.add name labels
            | _ -> labels
          in
          scan labels words word rest
      | instr :: rest ->
          let words =
            if usesFlags instr then IntSet.add word words else words
          in
          scan labels words (word + 1) rest
    in
    scan StringSet.empty IntSet.empty 0 instructions
  in
  let fusible word branch rest =
    (not (IntSet.mem (word + 1) targets))
    && (match nextInstr rest with
      | Some next -> not (usesFlags next)
      | None -> true)
    &&
    match branch with
    | S.B_cond_label (_, label) -> not (StringSet.mem label flagLabels)
    | S.B_cond (_, offset) -> not (IntSet.mem (word + 1 + offset) flagWords)
    | _ -> false
  in
  let labelAt word =
    if IntSet.mem word targets then [ A.Label (T.branchTarget word) ] else []
  in
  let rec go word x8 acc = function
    | [] -> Ok (forwardStores (List.concat (List.rev (labelAt word :: acc))))
    | ((S.CMP_imm _ | S.CMP_reg _) as compare)
      :: ((S.B_cond_label (c, _) | S.B_cond (c, _)) as branch)
      :: rest
      when fusible word branch rest ->
        let label =
          match branch with
          | S.B_cond_label (_, label) -> label
          | S.B_cond (_, offset) -> T.branchTarget (word + 1 + offset)
          | _ -> Crash.crash "ARMv7: fused branch"
        in
        go (word + 2) None
          ((labelAt word @ T.compareAndBranch compare c label) :: acc)
          rest
    | instr :: rest -> (
        let label = if isWordInstr instr then labelAt word else [] in
        match T.translate ~data ~word ~x8 instr with
        | Error e -> Error e
        | Ok items ->
            let x8 =
              match instr with
              | S.MOVZ (S.X8, n, 0) -> Some n
              | S.Label _ -> x8
              | _ -> None
            in
            go
              (if isWordInstr instr then word + 1 else word)
              x8 ((label @ items) :: acc) rest)
  in
  go 0 None [] instructions

let le16 buffer value = Buffer.add_uint16_le buffer value

let le32 buffer value =
  Buffer.add_int32_le buffer (Int32.of_int (value land 0xFFFFFFFF))

(* Unloaded .text/.symtab/.strtab/.shstrtab section headers naming every
   code label, so objdump, gdb and perf can name addresses. Offsets are
   relative to the block until [relocateSections] places it. *)
type symbolBlock = { body : bytes; headersOffset : int }

let symbolSections labels codeEnd =
  let named =
    StringOrder.Map.bindings labels
    |> List.filter (fun (name, _) ->
        not (String.starts_with ~prefix:"__armv7_w" name))
  in
  let strtab = Buffer.create 4096 in
  Buffer.add_char strtab '\000';
  let symtab = Buffer.create (16 * (List.length named + 1)) in
  Buffer.add_string symtab (String.make 16 '\000');
  List.iter
    (fun (name, address) ->
      le32 symtab (Buffer.length strtab);
      Buffer.add_string strtab name;
      Buffer.add_char strtab '\000';
      le32 symtab address;
      le32 symtab 0;
      Buffer.add_char symtab '\002' (* STB_LOCAL, STT_FUNC *);
      Buffer.add_char symtab '\000';
      Buffer.add_uint16_le symtab 1)
    named;
  let shstrtab = "\000.text\000.symtab\000.strtab\000.shstrtab\000" in
  let strOffset = Buffer.length symtab in
  let shstrOffset = strOffset + Buffer.length strtab in
  let headersOffset = align (shstrOffset + String.length shstrtab) 4 in
  let body = Buffer.create (headersOffset + (5 * 40)) in
  Buffer.add_buffer body symtab;
  Buffer.add_buffer body strtab;
  Buffer.add_string body shstrtab;
  Buffer.add_string body
    (String.make (headersOffset - Buffer.length body) '\000');
  let header name kind flags address offset size link info entsize =
    List.iter (le32 body)
      [ name; kind; flags; address; offset; size; link; info; 4; entsize ]
  in
  Buffer.add_string body (String.make 40 '\000');
  header 1 1 6 codeAddress headerSize (codeEnd - codeAddress) 0 0 0;
  header 7 2 0 0 0 (Buffer.length symtab) 3 (List.length named + 1) 16;
  header 15 3 0 0 strOffset (Buffer.length strtab) 0 0 0;
  header 23 3 0 0 shstrOffset (String.length shstrtab) 0 0 0;
  { body = Buffer.to_bytes body; headersOffset }

let relocateSections block position =
  let bytes = Bytes.copy block.body in
  List.iter
    (fun index ->
      let field = block.headersOffset + (40 * index) + 16 in
      let value = Int32.to_int (Bytes.get_int32_le bytes field) in
      Bytes.set_int32_le bytes field (Int32.of_int (value + position)))
    [ 2; 3; 4 ];
  bytes

let emitBinary instructions =
  let stringPool, floatPool = ARM64_Resolve.collectPools instructions in
  let floatData =
    Backend_Arm64_Binary_Generation_ELF.createFloatData floatPool
  in
  let stringData =
    Backend_Arm64_Binary_Generation_ELF.createStringData stringPool
  in
  let stringOffsets =
    Array.fold_left
      (fun (offsets, offset) (_, len) ->
        (offset :: offsets, offset + 16 + align len 8))
      ([], 0) stringPool.LiteralPool.strings
    |> fst |> List.rev |> Array.of_list
  in
  let floatBytes = Bytes.length floatData in
  let data = function
    | S.FloatLiteral value -> (
        match
          LiteralPool.FloatBitsMap.find_opt
            (Int64.bits_of_float value)
            floatPool.LiteralPool.floatBitsToId
        with
        | Some id -> A.Data (8 * id)
        | None -> Crash.crash "ARMv7: float literal missing from pool")
    | S.StringLiteral value -> (
        match
          StringOrder.Map.find_opt value stringPool.LiteralPool.stringToId
        with
        | Some id -> A.Data (floatBytes + stringOffsets.(id))
        | None -> Crash.crash "ARMv7: string literal missing from pool")
    | S.Named _ -> A.Bss leakCounterOffset
  in
  match translateProgram data instructions with
  | Error e -> Error e
  | Ok program -> (
      let items =
        startup @ udivHelper @ sdivHelper @ clockHelper @ intToFloatHelper
        @ floatToIntHelper @ stackFaultHelper
        @ (A.Label arm64EntryLabel :: program)
      in
      let dataStart codeEnd = align codeEnd 8 in
      let fileEnd codeEnd =
        dataStart codeEnd + floatBytes + Bytes.length stringData
      in
      let bssStart codeEnd = align (fileEnd codeEnd) 0x10000 + 0x10000 in
      match
        A.assemble codeAddress
          (fun codeEnd offset -> dataStart codeEnd + offset)
          (fun codeEnd offset -> bssStart codeEnd + offset)
          items
      with
      | Error e -> Error e
      | Ok (code, codeEnd, labels) ->
          let fileSize = fileEnd codeEnd - baseAddress in
          let symbols = symbolSections labels codeEnd in
          let sectionsOffset = align fileSize 4 in
          let buffer =
            Buffer.create (sectionsOffset + Bytes.length symbols.body)
          in
          Buffer.add_string buffer "\127ELF\001\001\001";
          Buffer.add_string buffer (String.make 9 '\000');
          le16 buffer 2 (* ET_EXEC *);
          le16 buffer 40 (* EM_ARM *);
          le32 buffer 1;
          le32 buffer codeAddress (* entry: startup is first *);
          le32 buffer 52;
          le32 buffer (sectionsOffset + symbols.headersOffset);
          le32 buffer 0x05000400 (* EABI5, hard-float *);
          le16 buffer 52;
          le16 buffer 32;
          le16 buffer 2;
          le16 buffer 40;
          le16 buffer 5;
          le16 buffer 4;
          let segment kind offset address fileBytes memBytes flags =
            List.iter (le32 buffer)
              [
                kind;
                offset;
                address;
                address;
                fileBytes;
                memBytes;
                flags;
                0x1000;
              ]
          in
          segment 1 0 baseAddress fileSize fileSize 5;
          segment 1 0 (bssStart codeEnd) 0 bssBytes 6;
          Buffer.add_bytes buffer code;
          Buffer.add_string buffer
            (String.make (dataStart codeEnd - codeEnd) '\000');
          Buffer.add_bytes buffer floatData;
          Buffer.add_bytes buffer stringData;
          Buffer.add_string buffer
            (String.make (sectionsOffset - fileSize) '\000');
          Buffer.add_bytes buffer (relocateSections symbols sectionsOffset);
          Ok (Buffer.to_bytes buffer))
