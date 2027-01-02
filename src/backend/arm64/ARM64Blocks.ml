(* ARM64Blocks.ml - Lower terminators and order blocks for target fallthrough. *)
open ARM64CodeGenTypes
open ARM64Operands
open ARM64Instructions

(*
   Convert LIR terminator to ARM64 instructions
   epilogueLabel: the label to jump to for function return (handles stack cleanup)
   Jump to function epilogue (handles stack cleanup and RET)
   Branch if register is non-zero (true), otherwise fall through to else
   Use CBNZ (compare and branch if not zero) to true label
   Then unconditional branch to false label
   Branch if register is zero, otherwise fall through to non-zero case
   Use CBZ (compare and branch if zero) to zero label
   Then unconditional branch to non-zero label
   Branch if specified bit is zero, otherwise fall through to non-zero case
   Use TBZ (test bit and branch if zero) to zero label
   Branch if specified bit is non-zero, otherwise fall through to zero case
   Use TBNZ (test bit and branch if not zero) to non-zero label
   Then unconditional branch to zero label
   Branch based on condition flags (set by previous CMP)
   Use B.cond to true label, then unconditional branch to false label
*)
let convertTerminator epilogueLabel nextLabel terminator =
  match terminator with
  | LIR.Ret ->
      if nextLabel = None then Ok [] else Ok [ Symbolic.B_label epilogueLabel ]
  | LIR.Branch (reg, LIR.Label trueLbl, LIR.Label falseLbl) ->
      lirRegToARM64Reg reg
      |> Result.map (fun reg ->
          [ Symbolic.CBNZ (reg, trueLbl) ]
          @
          if nextLabel = Some falseLbl then []
          else [ Symbolic.B_label falseLbl ])
  | LIR.BranchZero (reg, LIR.Label zeroLbl, LIR.Label nonZeroLbl) ->
      lirRegToARM64Reg reg
      |> Result.map (fun reg ->
          [ Symbolic.CBZ (reg, zeroLbl) ]
          @
          if nextLabel = Some nonZeroLbl then []
          else [ Symbolic.B_label nonZeroLbl ])
  | LIR.BranchBitZero (reg, bit, LIR.Label zeroLbl, LIR.Label nonZeroLbl) ->
      lirRegToARM64Reg reg
      |> Result.map (fun reg ->
          [ Symbolic.TBZ_label (reg, bit, zeroLbl) ]
          @
          if nextLabel = Some nonZeroLbl then []
          else [ Symbolic.B_label nonZeroLbl ])
  | LIR.BranchBitNonZero (reg, bit, LIR.Label nonZeroLbl, LIR.Label zeroLbl) ->
      lirRegToARM64Reg reg
      |> Result.map (fun reg ->
          [ Symbolic.TBNZ_label (reg, bit, nonZeroLbl) ]
          @
          if nextLabel = Some zeroLbl then [] else [ Symbolic.B_label zeroLbl ])
  | LIR.Jump (LIR.Label label) ->
      if nextLabel = Some label then Ok [] else Ok [ Symbolic.B_label label ]
  | LIR.CondBranch (condition, LIR.Label trueLbl, LIR.Label falseLbl) ->
      let condition =
        match condition with
        | LIR.EQ -> Symbolic.EQ
        | LIR.NE -> Symbolic.NE
        | LIR.LT -> Symbolic.LT
        | LIR.GT -> Symbolic.GT
        | LIR.LE -> Symbolic.LE
        | LIR.GE -> Symbolic.GE
        | LIR.ULT -> Symbolic.LO
        | LIR.UGT -> Symbolic.HI
        | LIR.ULE -> Symbolic.LS
        | LIR.UGE -> Symbolic.HS
      in
      Ok
        ([ Symbolic.B_cond_label (condition, trueLbl) ]
        @
        if nextLabel = Some falseLbl then [] else [ Symbolic.B_label falseLbl ]
        )

(*
   Convert LIR basic block to ARM64 instructions (with label)
   epilogueLabel: passed through to terminator for Ret handling
*)
let lirInstructionCaseNames =
  [|
    "Mov";
    "Phi";
    "Store";
    "Add";
    "Sub";
    "Mul";
    "Sdiv";
    "Udiv";
    "Msub";
    "Madd";
    "Cmp";
    "Cset";
    "Select";
    "And";
    "And_imm";
    "Orr";
    "Eor";
    "Lsl";
    "Lsr";
    "Asr";
    "Lsl_imm";
    "Lsr_imm";
    "Asr_imm";
    "Neg";
    "Mvn";
    "Sxtb";
    "Sxth";
    "Sxtw";
    "Uxtb";
    "Uxth";
    "Uxtw";
    "Call";
    "TailCall";
    "IndirectCall";
    "IndirectTailCall";
    "SaveRegs";
    "RestoreRegs";
    "ArgMoves";
    "TailArgMoves";
    "FArgMoves";
    "PrintInt64";
    "PrintUInt64";
    "PrintBool";
    "PrintInt64NoNewline";
    "PrintUInt64NoNewline";
    "PrintBoolNoNewline";
    "PrintFloat";
    "PrintFloatNoNewline";
    "PrintString";
    "StdoutWrite";
    "RuntimeError";
    "RuntimeErrorString";
    "PrintHeapStringNoNewline";
    "PrintChars";
    "PrintBlob";
    "PrintList";
    "PrintSum";
    "PrintRecord";
    "FPhi";
    "FMov";
    "FLoad";
    "FSpillLoad";
    "FSpillStore";
    "FAdd";
    "FSub";
    "FMul";
    "FMadd";
    "FDiv";
    "FNeg";
    "FAbs";
    "FSqrt";
    "FCmp";
    "Int64ToFloat";
    "FloatToInt64";
    "GpToFp";
    "FpToGp";
    "HeapAlloc";
    "HeapStore";
    "HeapLoad";
    "RefCountInc";
    "RefCountDec";
    "StringConcat";
    "CanonicalBufferEq";
    "PrintHeapString";
    "LoadFuncAddr";
    "RawAlloc";
    "MappedAlloc";
    "RawFree";
    "MappedFree";
    "RawGet";
    "RawGetByte";
    "RawWriteWord";
    "RawWriteByte";
    "RawSlotInit";
    "RefCountIncString";
    "RefCountDecString";
    "RefCountIncInt";
    "RefCountDecInt";
    "RandomInt64";
    "DateTimeNow";
    "Sleep";
    "CliNative";
    "FloatToString";
    "RawFreeSized";
    "StringAppendOwned";
    "PopCount64";
    "X64Rem";
    "FloatHeapLoad";
    "RecycleFixedBlock";
    "RefCountDecField";
  |]

let readLirInstructionTag = function
  | LIR.Mov _ -> 0
  | LIR.Phi _ -> 1
  | LIR.Store _ -> 2
  | LIR.Add _ -> 3
  | LIR.Sub _ -> 4
  | LIR.Mul _ -> 5
  | LIR.Sdiv _ -> 6
  | LIR.Udiv _ -> 7
  | LIR.Msub _ -> 8
  | LIR.Madd _ -> 9
  | LIR.Cmp _ -> 10
  | LIR.Cset _ -> 11
  | LIR.Select _ -> 12
  | LIR.And _ -> 13
  | LIR.And_imm _ -> 14
  | LIR.Orr _ -> 15
  | LIR.Eor _ -> 16
  | LIR.Lsl _ -> 17
  | LIR.Lsr _ -> 18
  | LIR.Asr _ -> 19
  | LIR.Lsl_imm _ -> 20
  | LIR.Lsr_imm _ -> 21
  | LIR.Asr_imm _ -> 22
  | LIR.Neg _ -> 23
  | LIR.Mvn _ -> 24
  | LIR.Sxtb _ -> 25
  | LIR.Sxth _ -> 26
  | LIR.Sxtw _ -> 27
  | LIR.Uxtb _ -> 28
  | LIR.Uxth _ -> 29
  | LIR.Uxtw _ -> 30
  | LIR.Call _ -> 31
  | LIR.TailCall _ -> 32
  | LIR.IndirectCall _ -> 33
  | LIR.IndirectTailCall _ -> 34
  | LIR.SaveRegs _ -> 35
  | LIR.RestoreRegs _ -> 36
  | LIR.ArgMoves _ -> 37
  | LIR.TailArgMoves _ -> 38
  | LIR.FArgMoves _ -> 39
  | LIR.PrintInt64 _ -> 40
  | LIR.PrintUInt64 _ -> 41
  | LIR.PrintBool _ -> 42
  | LIR.PrintInt64NoNewline _ -> 43
  | LIR.PrintUInt64NoNewline _ -> 44
  | LIR.PrintBoolNoNewline _ -> 45
  | LIR.PrintFloat _ -> 46
  | LIR.PrintFloatNoNewline _ -> 47
  | LIR.PrintString _ -> 48
  | LIR.StdoutWrite _ -> 49
  | LIR.RuntimeError _ -> 50
  | LIR.RuntimeErrorString _ -> 51
  | LIR.PrintHeapStringNoNewline _ -> 52
  | LIR.PrintChars _ -> 53
  | LIR.PrintBlob _ -> 54
  | LIR.PrintList _ -> 55
  | LIR.PrintSum _ -> 56
  | LIR.PrintRecord _ -> 57
  | LIR.FPhi _ -> 58
  | LIR.FMov _ -> 59
  | LIR.FLoad _ -> 60
  | LIR.FSpillLoad _ -> 61
  | LIR.FSpillStore _ -> 62
  | LIR.FAdd _ -> 63
  | LIR.FSub _ -> 64
  | LIR.FMul _ -> 65
  | LIR.FMadd _ -> 66
  | LIR.FDiv _ -> 67
  | LIR.FNeg _ -> 68
  | LIR.FAbs _ -> 69
  | LIR.FSqrt _ -> 70
  | LIR.FCmp _ -> 71
  | LIR.Int64ToFloat _ -> 72
  | LIR.FloatToInt64 _ -> 73
  | LIR.GpToFp _ -> 74
  | LIR.FpToGp _ -> 75
  | LIR.HeapAlloc _ -> 76
  | LIR.HeapStore _ -> 77
  | LIR.HeapLoad _ -> 78
  | LIR.RefCountInc _ -> 79
  | LIR.RefCountDec _ -> 80
  | LIR.StringConcat _ -> 81
  | LIR.CanonicalBufferEq _ -> 82
  | LIR.PrintHeapString _ -> 83
  | LIR.LoadFuncAddr _ -> 84
  | LIR.RawAlloc _ -> 85
  | LIR.MappedAlloc _ -> 86
  | LIR.RawFree _ -> 87
  | LIR.RawFreeSized _ -> 103
  | LIR.RecycleFixedBlock _ -> 108
  | LIR.RefCountDecField _ -> 109
  | LIR.StringAppendOwned _ -> 104
  | LIR.PopCount64 _ -> 105
  | LIR.X64Rem _ -> 106
  | LIR.FloatHeapLoad _ -> 107
  | LIR.MappedFree _ -> 88
  | LIR.RawGet _ -> 89
  | LIR.RawGetByte _ -> 90
  | LIR.RawWriteWord _ -> 91
  | LIR.RawWriteByte _ -> 92
  | LIR.RawSlotInit _ -> 93
  | LIR.RefCountIncString _ -> 94
  | LIR.RefCountDecString _ -> 95
  | LIR.RefCountIncInt _ -> 96
  | LIR.RefCountDecInt _ -> 97
  | LIR.RandomInt64 _ -> 98
  | LIR.DateTimeNow _ -> 99
  | LIR.Sleep _ -> 100
  | LIR.CliNative _ -> 101
  | LIR.FloatToString _ -> 102

let lirInstructionOpcode instruction =
  let tag = readLirInstructionTag instruction in
  if tag < 0 || tag >= Array.length lirInstructionCaseNames then
    Crash.crash
      (Printf.sprintf "ARM64 LIR profiling received invalid instruction tag %d"
         tag)
  else lirInstructionCaseNames.(tag)

let lirInstructionProfileDetail = function
  | LIR.RefCountInc (_, payloadSize, kind, metadata)
  | LIR.RefCountDec (_, payloadSize, kind, metadata) ->
      let sourceType =
        Option.bind metadata (fun value -> value.MemoryModel.sourceType)
        |> Option.map CheckingDiagnostics.typeToString
        |> Option.value ~default:"unknown"
      in
      let kind =
        match kind with
        | LIR.GenericHeap -> "GenericHeap"
        | LIR.StreamHeap -> "StreamHeap"
        | LIR.TaggedList -> "TaggedList"
        | LIR.DictHeap -> "DictHeap"
        | LIR.ClosureHeap -> "ClosureHeap"
      in
      Printf.sprintf "%s:%d:%s" kind payloadSize sourceType
  | _ -> ""
[@@warning "-4"]

(* At Ret the only live integer result is X0. These instructions read all
   inputs before writing a single destination, even when X0 is a source.
   Keep both expansions intact for other producers (e.g. a writeback load
   or a sequence with internal branches). *)
let returnInstruction result instruction =
  let open Symbolic in
  match instruction with
  | LDRB (d, base, index) when d = result -> Some (LDRB (X0, base, index))
  | LDRB_imm (d, base, offset) when d = result ->
      Some (LDRB_imm (X0, base, offset))
  | LDR (d, base, offset) when d = result -> Some (LDR (X0, base, offset))
  | LDR_index (d, base, index) when d = result ->
      Some (LDR_index (X0, base, index))
  | LDUR (d, base, offset) when d = result -> Some (LDUR (X0, base, offset))
  | ADD_imm (d, x, n) when d = result -> Some (ADD_imm (X0, x, n))
  | SUB_imm (d, x, n) when d = result -> Some (SUB_imm (X0, x, n))
  | ADD_reg (d, x, y) when d = result -> Some (ADD_reg (X0, x, y))
  | SUB_reg (d, x, y) when d = result -> Some (SUB_reg (X0, x, y))
  | MUL (d, x, y) when d = result -> Some (MUL (X0, x, y))
  | AND_imm (d, x, n) when d = result -> Some (AND_imm (X0, x, n))
  | AND_reg (d, x, y) when d = result -> Some (AND_reg (X0, x, y))
  | ORR_reg (d, x, y) when d = result -> Some (ORR_reg (X0, x, y))
  | EOR_reg (d, x, y) when d = result -> Some (EOR_reg (X0, x, y))
  | CSET (d, cond) when d = result -> Some (CSET (X0, cond))
  | CSEL (d, x, y, cond) when d = result -> Some (CSEL (X0, x, y, cond))
  | _ -> None
[@@warning "-4"]

(* Pair only complete single-instruction expansions. A longer expansion
   can contain branches with fixed offsets. The first load must leave the
   base intact for the second, and LDP requires distinct destinations. *)
let collectBlockInstructions terminator results =
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | Error error :: _ -> Error error
    | Ok [ Symbolic.LDR (first, base, offset) ]
      :: Ok [ Symbolic.LDR (second, nextBase, nextOffset) ]
      :: rest
      when base = nextBase && first <> base && first <> second && offset >= 0
           && offset <= 504
           && offset mod 8 = 0
           && nextOffset = offset + 8 ->
        collect (Symbolic.LDP (first, second, base, offset) :: acc) rest
    | [
        Ok [ producer ]; Ok [ (Symbolic.MOV_reg (Symbolic.X0, result) as move) ];
      ]
      when terminator = LIR.Ret -> (
        match returnInstruction result producer with
        | Some instruction -> collect (instruction :: acc) []
        | None -> collect (move :: producer :: acc) [])
    | Ok instructions :: rest -> collect (List.rev_append instructions acc) rest
  in
  collect [] results
[@@warning "-4"]

let convertBlock (ctx : codeGenContext) epilogueLabel nextBlock
    (block : LIR.basicBlock) =
  let (LIR.Label label) = block.LIR.label in
  let results =
    List.mapi
      (fun index instruction ->
        let instructionCtx =
          { ctx with instructionSite = Printf.sprintf "%s_%d" label index }
        in
        match ctx.recordLirOpExpansion with
        | None -> convertInstr instructionCtx instruction
        | Some record ->
            let started = Mtime_clock.elapsed_ns () in
            convertInstr instructionCtx instruction
            |> Result.map (fun instructions ->
                let elapsedTicks =
                  Int64.sub (Mtime_clock.elapsed_ns ()) started
                in
                record ctx.functionName
                  (lirInstructionOpcode instruction)
                  (lirInstructionProfileDetail instruction)
                  (List.length instructions) elapsedTicks;
                instructions))
      block.LIR.instrs
  in
  match collectBlockInstructions block.LIR.terminator results with
  | Error error -> Error error
  | Ok instructions ->
      let nextLabel =
        Option.map
          (fun (next : LIR.basicBlock) ->
            let (LIR.Label label) = next.LIR.label in
            label)
          nextBlock
      in
      convertTerminator epilogueLabel nextLabel block.LIR.terminator
      |> Result.map (fun terminator ->
          Symbolic.Label label :: (instructions @ terminator))

(*
   Convert LIR CFG to ARM64 instructions
   epilogueLabel: passed through to blocks for Ret handling
*)
let convertCFG (ctx : codeGenContext) epilogueLabel cfg =
  match
    LIR.layoutBlocks cfg
    |> Result.map_error (fun error ->
        "ARM64 codegen: function " ^ ctx.functionName ^ ": " ^ error)
  with
  | Error error -> Error error
  | Ok blocks ->
      let results =
        List.mapi
          (fun index block ->
            convertBlock ctx epilogueLabel
              (List.nth_opt blocks (index + 1))
              block)
          blocks
      in
      ResultList.collectResults Fun.id results
