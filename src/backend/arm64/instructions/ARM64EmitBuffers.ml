(*
   ARM64EmitBuffers.ml - Emit arm64 instructions for buffers operations.
*)
[@@@warning "-4"]

let bind f value = Result.bind value f

let physicalName = function
  | LIR.X0 -> "X0"
  | LIR.X1 -> "X1"
  | LIR.X2 -> "X2"
  | LIR.X3 -> "X3"
  | LIR.X4 -> "X4"
  | LIR.X5 -> "X5"
  | LIR.X6 -> "X6"
  | LIR.X7 -> "X7"
  | LIR.X8 -> "X8"
  | LIR.X9 -> "X9"
  | LIR.X10 -> "X10"
  | LIR.X11 -> "X11"
  | LIR.X12 -> "X12"
  | LIR.X13 -> "X13"
  | LIR.X14 -> "X14"
  | LIR.X15 -> "X15"
  | LIR.X16 -> "X16"
  | LIR.X17 -> "X17"
  | LIR.X19 -> "X19"
  | LIR.X20 -> "X20"
  | LIR.X21 -> "X21"
  | LIR.X22 -> "X22"
  | LIR.X23 -> "X23"
  | LIR.X24 -> "X24"
  | LIR.X25 -> "X25"
  | LIR.X26 -> "X26"
  | LIR.X27 -> "X27"
  | LIR.X29 -> "X29"
  | LIR.X30 -> "X30"
  | LIR.SP -> "SP"

let operandText operand =
  let open StructuralValue in
  let reg = function
    | LIR.Physical p -> Union ("Physical", [ Scalar (physicalName p) ])
    | LIR.Virtual n -> Union ("Virtual", [ Scalar (string_of_int n) ])
  in
  StructuralFormat.format
    (match operand with
    | LIR.Imm n -> Union ("Imm", [ Scalar (Int64.to_string n ^ "L") ])
    | LIR.FloatImm value ->
        Union ("FloatImm", [ Scalar (FloatFormat.structural value) ])
    | LIR.Reg r -> Union ("Reg", [ reg r ])
    | LIR.StackSlot n -> Union ("StackSlot", [ Scalar (string_of_int n) ])
    | LIR.StringSymbol text -> Union ("StringSymbol", [ Text text ])
    | LIR.FloatSymbol value ->
        Union ("FloatSymbol", [ Scalar (FloatFormat.structural value) ])
    | LIR.FuncAddr id -> Union ("FuncAddr", [ AST.DiagnosticFormatting.func id ]))

open ARM64CodeGenTypes
open HeapAllocation
open LeakAccounting
open ARM64Operands

(*
   Canonical buffers share the [refcount:8][length:8][data:N] layout. Compare the
   representation directly without allocating or calling stdlib code.
*)
let emitGeneralBufferEq (ctx : codeGenContext)
    (kind : MemoryModel.canonicalBufferKind) (dest : LIR.reg)
    (left : LIR.operand) (right : LIR.operand) =
  lirRegToARM64Reg dest
  |> bind (fun destReg ->
      let materialize operand target =
        match operand with
        | LIR.Reg reg ->
            lirRegToARM64Reg reg
            |> Result.map (fun source ->
                if source = target then []
                else [ Symbolic.MOV_reg (target, source) ])
        | LIR.StringSymbol value ->
            let labelRef = stringDataLabel value in
            Ok
              [
                Symbolic.ADRP (target, labelRef);
                Symbolic.ADD_label (target, target, labelRef);
              ]
        | _ -> Error "CanonicalBufferEq requires StringSymbol or Reg operands"
      in
      let label suffix =
        Printf.sprintf "__canonical_buffer_eq_%s_%s_%s" ctx.functionName
          ctx.instructionSite suffix
      in
      let wordLoop = label "words" in
      let byteLoop = label "bytes" in
      let equalLabel = label "equal" in
      let unequalLabel = label "unequal" in
      let doneLabel = label "done" in
      materialize left Symbolic.X8
      |> bind (fun leftInstrs ->
          materialize right Symbolic.X9
          |> Result.map (fun rightInstrs ->
              leftInstrs @ rightInstrs
              @ [
                  Symbolic.CMP_reg (Symbolic.X8, Symbolic.X9);
                  Symbolic.B_cond_label (Symbolic.EQ, equalLabel);
                ]
              @ (if
                   kind = MemoryModel.NullableUtf8String
                   || kind = MemoryModel.NullableGraphemeCluster
                 then
                   [
                     Symbolic.CMP_imm (Symbolic.X8, 0);
                     Symbolic.B_cond_label (Symbolic.EQ, unequalLabel);
                     Symbolic.CMP_imm (Symbolic.X9, 0);
                     Symbolic.B_cond_label (Symbolic.EQ, unequalLabel);
                   ]
                 else [])
              @ [
                  Symbolic.LDR (Symbolic.X10, Symbolic.X8, 8);
                  Symbolic.LDR (Symbolic.X12, Symbolic.X9, 8);
                  Symbolic.CMP_reg (Symbolic.X10, Symbolic.X12);
                  Symbolic.B_cond_label (Symbolic.NE, unequalLabel);
                  Symbolic.ADD_imm (Symbolic.X8, Symbolic.X8, 16);
                  Symbolic.ADD_imm (Symbolic.X9, Symbolic.X9, 16);
                  Symbolic.Label wordLoop;
                  Symbolic.CMP_imm (Symbolic.X10, 8);
                  Symbolic.B_cond_label (Symbolic.LT, byteLoop);
                  Symbolic.LDR (Symbolic.X11, Symbolic.X8, 0);
                  Symbolic.LDR (Symbolic.X13, Symbolic.X9, 0);
                  Symbolic.CMP_reg (Symbolic.X11, Symbolic.X13);
                  Symbolic.B_cond_label (Symbolic.NE, unequalLabel);
                  Symbolic.ADD_imm (Symbolic.X8, Symbolic.X8, 8);
                  Symbolic.ADD_imm (Symbolic.X9, Symbolic.X9, 8);
                  Symbolic.SUB_imm (Symbolic.X10, Symbolic.X10, 8);
                  Symbolic.B_label wordLoop;
                  Symbolic.Label byteLoop;
                  Symbolic.CMP_imm (Symbolic.X10, 0);
                  Symbolic.B_cond_label (Symbolic.EQ, equalLabel);
                  Symbolic.LDRB_imm (Symbolic.X11, Symbolic.X8, 0);
                  Symbolic.LDRB_imm (Symbolic.X13, Symbolic.X9, 0);
                  Symbolic.CMP_reg (Symbolic.X11, Symbolic.X13);
                  Symbolic.B_cond_label (Symbolic.NE, unequalLabel);
                  Symbolic.ADD_imm (Symbolic.X8, Symbolic.X8, 1);
                  Symbolic.ADD_imm (Symbolic.X9, Symbolic.X9, 1);
                  Symbolic.SUB_imm (Symbolic.X10, Symbolic.X10, 1);
                  Symbolic.B_label byteLoop;
                  Symbolic.Label equalLabel;
                  Symbolic.MOVZ (Symbolic.X11, 1, 0);
                  Symbolic.B_label doneLabel;
                  Symbolic.Label unequalLabel;
                  Symbolic.MOVZ (Symbolic.X11, 0, 0);
                  Symbolic.Label doneLabel;
                ]
              @
              if destReg = Symbolic.X11 then []
              else [ Symbolic.MOV_reg (destReg, Symbolic.X11) ])))

(* A length mismatch branches straight to CSET with Z clear. For two to
   eight bytes, end the word load exactly at the end of the data. On
   little-endian ARM64 the preceding bytes are high, zero bytes of the
   checked length field. This never reads allocation padding. *)
let shortLiteralEq (ctx : codeGenContext) dest source value =
  let open Symbolic in
  let length = String.length value in
  let header = [ LDR (X10, source, 8); CMP_imm (X10, length) ] in
  let result = [ CSET (dest, EQ) ] in
  if length = 0 then header @ result
  else
    let doneLabel =
      Printf.sprintf "__canonical_buffer_eq_%s_%s_done" ctx.functionName
        ctx.instructionSite
    in
    let compare =
      if length = 1 then
        [ LDRB_imm (X10, source, 16); CMP_imm (X10, Char.code value.[0]) ]
      else
        let padded = String.make (8 - length) '\000' ^ value in
        LDUR (X10, source, 8 + length)
        :: loadImmediate X9 (String.get_int64_le padded 0)
        @ [ CMP_reg (X10, X9) ]
    in
    header
    @ [ B_cond_label (NE, doneLabel) ]
    @ compare @ [ Label doneLabel ] @ result

let emitCanonicalBufferEq ctx kind dest left right =
  match (kind, left, right) with
  | ( (MemoryModel.Utf8String | MemoryModel.GraphemeCluster),
      LIR.Reg source,
      LIR.StringSymbol value )
  | ( (MemoryModel.Utf8String | MemoryModel.GraphemeCluster),
      LIR.StringSymbol value,
      LIR.Reg source )
    when String.length value <= 8 ->
      lirRegToARM64Reg dest
      |> bind (fun destReg ->
          lirRegToARM64Reg source
          |> Result.map (fun sourceReg ->
              shortLiteralEq ctx destReg sourceReg value))
  | _ -> emitGeneralBufferEq ctx kind dest left right

(* X14 = a fresh buffer for X13 bytes of text and its two-word header *)
let allocateStringBuffer (ctx : codeGenContext) =
  [
    Symbolic.ADD_imm (Symbolic.X15, Symbolic.X13, 23);
    Symbolic.AND_imm (Symbolic.X15, Symbolic.X15, -8L);
  ]
  @
  if ctx.options.disableFreeList then
    [
      Symbolic.MOV_reg (Symbolic.X14, Symbolic.X28);
      Symbolic.ADD_reg (Symbolic.X28, Symbolic.X28, Symbolic.X15);
    ]
  else
    [
      Symbolic.STP_pre (Symbolic.X30, Symbolic.X15, Symbolic.SP, -16);
      Symbolic.BL blockAllocLabel;
      Symbolic.LDP_post (Symbolic.X30, Symbolic.X15, Symbolic.SP, 16);
    ]

(* Copy into the fresh suffix at X16, consuming the source pointer and
   length. A previous operand may leave X16 unaligned. ARM64 permits word
   accesses to normal memory, but neither end may overrun its byte range. *)
let copyStringBytes source length =
  let open Symbolic in
  [
    CMP_imm (length, 8);
    B_cond (LO, 8);
    LDR (X8, source, 0);
    STR (X8, X16, 0);
    ADD_imm (source, source, 8);
    ADD_imm (X16, X16, 8);
    SUB_imm (length, length, 8);
    CMP_imm (length, 8);
    B_cond (HS, -6);
    CBZ_offset (length, 7);
    LDRB_imm (X8, source, 0);
    STRB_reg (X8, X16);
    ADD_imm (source, source, 1);
    ADD_imm (X16, X16, 1);
    SUBS_imm (length, length, 1);
    B_cond (NE, -5);
  ]

let emitStringConcatBinary (ctx : codeGenContext) (dest : LIR.reg)
    (left : LIR.operand) (right : LIR.operand) =
  lirRegToARM64Reg dest
  |> bind (fun destReg ->
      let loadOperandInfo (operand : LIR.operand) (addrReg : Symbolic.reg)
          (lenReg : Symbolic.reg) =
        match operand with
        | LIR.StringSymbol value ->
            let len = utf8Len value in
            let labelRef = stringDataLabel value in
            Ok
              ([
                 Symbolic.ADRP (addrReg, labelRef);
                 Symbolic.ADD_label (addrReg, addrReg, labelRef);
                 Symbolic.ADD_imm (addrReg, addrReg, 16);
               ]
              @ loadImmediate lenReg (Int64.of_int len))
        | LIR.Reg reg ->
            lirRegToARM64Reg reg
            |> Result.map (fun srcReg ->
                [
                  Symbolic.LDR (lenReg, srcReg, 8);
                  Symbolic.ADD_imm (addrReg, srcReg, 16);
                ])
        | other ->
            Error
              ("StringConcat requires StringSymbol or Reg operand, got: "
             ^ operandText other)
      in
      loadOperandInfo left Symbolic.X9 Symbolic.X10
      |> bind (fun leftInstrs ->
          loadOperandInfo right Symbolic.X11 Symbolic.X12
          |> Result.map (fun rightInstrs ->
              let calcTotal =
                [ Symbolic.ADD_reg (Symbolic.X13, Symbolic.X10, Symbolic.X12) ]
              in
              let allocate = allocateStringBuffer ctx in
              let storeHeader =
                [
                  Symbolic.MOVZ (Symbolic.X15, 1, 0);
                  Symbolic.STR (Symbolic.X15, Symbolic.X14, 0);
                  Symbolic.STR (Symbolic.X13, Symbolic.X14, 8);
                ]
              in
              let copyLeft =
                Symbolic.ADD_imm (Symbolic.X16, Symbolic.X14, 16)
                :: copyStringBytes Symbolic.X9 Symbolic.X10
              in
              let copyRight = copyStringBytes Symbolic.X11 Symbolic.X12 in
              let moveResult = [ Symbolic.MOV_reg (destReg, Symbolic.X14) ] in
              leftInstrs @ rightInstrs @ calcTotal @ allocate @ storeHeader
              @ copyLeft @ copyRight @ moveResult @ generateLeakCounterInc ctx)))

let loadConcatOperand (operand : LIR.operand) =
  match operand with
  | LIR.StringSymbol value ->
      let labelRef = stringDataLabel value in
      Ok
        ([
           Symbolic.ADRP (Symbolic.X9, labelRef);
           Symbolic.ADD_label (Symbolic.X9, Symbolic.X9, labelRef);
           Symbolic.ADD_imm (Symbolic.X9, Symbolic.X9, 16);
         ]
        @ loadImmediate Symbolic.X10 (Int64.of_int (utf8Len value)))
  | LIR.Reg reg ->
      lirRegToARM64Reg reg
      |> Result.map (fun source ->
          [
            Symbolic.LDR (Symbolic.X10, source, 8);
            Symbolic.ADD_imm (Symbolic.X9, source, 16);
          ])
  | LIR.StackSlot offset ->
      loadStackSlot Symbolic.X9 offset
      |> Result.map (fun loads ->
          loads
          @ [
              Symbolic.LDR (Symbolic.X10, Symbolic.X9, 8);
              Symbolic.ADD_imm (Symbolic.X9, Symbolic.X9, 16);
            ])
  | other ->
      Error ("StringConcat requires string operands, got: " ^ operandText other)

let copyConcatOperand loads = loads @ copyStringBytes Symbolic.X9 Symbolic.X10

(*
   Lower a concat tree as one length pass, one allocation, and one ordered copy pass.
*)
let emitStringConcatMany (ctx : codeGenContext) (dest : LIR.reg)
    (first : LIR.operand) (second : LIR.operand) (remaining : LIR.operand list)
    =
  let operands = first :: second :: remaining in
  lirRegToARM64Reg dest
  |> bind (fun destReg ->
      operands
      |> ResultList.mapResults loadConcatOperand
      |> Result.map (fun operandLoads ->
          let measure =
            [ Symbolic.MOVZ (Symbolic.X13, 0, 0) ]
            @ (operandLoads
              |> List.concat_map (fun loads ->
                  loads
                  @ [
                      Symbolic.ADD_reg (Symbolic.X13, Symbolic.X13, Symbolic.X10);
                    ]))
          in
          let allocate =
            allocateStringBuffer ctx
            @ [
                Symbolic.MOVZ (Symbolic.X15, 1, 0);
                Symbolic.STR (Symbolic.X15, Symbolic.X14, 0);
                Symbolic.STR (Symbolic.X13, Symbolic.X14, 8);
                Symbolic.ADD_imm (Symbolic.X16, Symbolic.X14, 16);
              ]
          in
          measure @ allocate
          @ (operandLoads |> List.concat_map copyConcatOperand)
          @ [ Symbolic.MOV_reg (destReg, Symbolic.X14) ]
          @ generateLeakCounterInc ctx))

let emitStringConcat ctx dest first second remaining =
  match remaining with
  | [] -> emitStringConcatBinary ctx dest first second
  | _ -> emitStringConcatMany ctx dest first second remaining

(* Use the allocator's current top and the old logical length to prove the
   buffer can grow without moving. Keep the old header intact until every
   operand has been copied, including any operand that aliases the first. *)
let emitStringAppendOwned ctx dest first second remaining =
  let open Symbolic in
  let site suffix =
    Printf.sprintf "__owned_append_%s_%s_%s" ctx.functionName
      ctx.instructionSite suffix
  in
  let allocateLabel = site "allocate" in
  let copySuffixLabel = site "copy_suffix" in
  let doneLabel = site "done" in
  let prepare =
    let ( let* ) = Result.bind in
    let* dest = lirRegToARM64Reg dest in
    let* firstLoads = loadConcatOperand first in
    let* suffixLoads =
      ResultList.mapResults loadConcatOperand (second :: remaining)
    in
    let* release =
      ARM64EmitReferenceCounts.emitRefCountDecString ctx
        (LIR.Reg (LIR.Physical LIR.X12))
    in
    Ok (dest, firstLoads, suffixLoads, release)
  in
  Result.map
    (fun (dest, firstLoads, suffixLoads, release) ->
      let measure =
        firstLoads
        @ [ SUB_imm (X12, X9, 16); MOV_reg (X13, X10) ]
        @ List.concat_map
            (fun loads -> loads @ [ ADD_reg (X13, X13, X10) ])
            suffixLoads
      in
      let tryExtend =
        [
          CMP_reg (X12, X27);
          B_cond_label (LO, allocateLabel);
          CMP_reg (X12, X28);
          B_cond_label (HS, allocateLabel);
          LDR (X15, X12, 0);
          CMP_imm (X15, 1);
          B_cond_label (NE, allocateLabel);
          LDR (X10, X12, 8);
          ADD_imm (X15, X10, 23);
          AND_imm (X15, X15, -8L);
          ADD_reg (X15, X12, X15);
          CMP_reg (X15, X28);
          B_cond_label (NE, allocateLabel);
          ADD_imm (X15, X13, 23);
          AND_imm (X15, X15, -8L);
          ADD_reg (X15, X12, X15);
          LDR (X11, X27, heapEndOffset);
          CMP_reg (X15, X11);
          B_cond_label (HI, allocateLabel);
          MOV_reg (X28, X15);
          MOV_reg (X14, X12);
          MOV_reg (X11, X13);
          ADD_imm (X16, X14, 16);
          ADD_reg (X16, X16, X10);
          B_label copySuffixLabel;
        ]
      in
      let copyFirst =
        [ Label allocateLabel ] @ allocateStringBuffer ctx
        @ generateLeakCounterInc ctx
        @ [
            MOVZ (X15, 1, 0);
            STR (X15, X14, 0);
            MOV_reg (X11, X13);
            ADD_imm (X16, X14, 16);
            ADD_imm (X9, X12, 16);
            LDR (X10, X12, 8);
          ]
        @ copyConcatOperand []
      in
      measure @ tryExtend @ copyFirst @ [ Label copySuffixLabel ]
      @ List.concat_map copyConcatOperand suffixLoads
      @ [ STR (X11, X14, 8); CMP_reg (X12, X14); B_cond_label (EQ, doneLabel) ]
      @ release
      @ [ Label doneLabel; MOV_reg (dest, X14) ])
    prepare
