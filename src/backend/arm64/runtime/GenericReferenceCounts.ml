(* GenericReferenceCounts.ml - Outline reusable fixed-layout destruction helpers. *)
open ARM64CodeGenTypes

(* Collection callers keep their traversal state in X0-X9. The lowered
   release operations preserve those registers, so save only the ones
   written by the helper's allocated loads and moves. Unknown instructions
   conservatively require the whole collection call envelope. *)
let preservationRegisters func =
  let open ARM64CalleeClobbers in
  let callerRegs = LIR.[ X0; X1; X2; X3; X4; X5; X6; X7; X8; X9 ] in
  let mark written = function
    | LIR.HeapLoad (LIR.Physical reg, _, _)
    | LIR.Mov (LIR.Physical reg, (LIR.Reg _ | LIR.StackSlot _)) ->
        Int64.logor written (intBit reg)
    | LIR.RefCountDec _ | LIR.RefCountDecString _ | LIR.RefCountDecInt _
    | LIR.RecycleFixedBlock _ ->
        written
    | _ -> ofInts callerRegs
  in
  let written =
    LIR.LabelMap.fold
      (fun _ (block : LIR.basicBlock) written ->
        List.fold_left mark written block.LIR.instrs)
      func.LIR.cfg.LIR.blocks 0L
  in
  List.filter (fun reg -> Int64.logand written (intBit reg) <> 0L) callerRegs
[@@warning "-4"]

(* The ordinary helper and the collection caller share a last-owner entry.
   Preserve the root and our caller's link register across field destruction. *)
let generateGenericDestroyHelper helperLabel payloadSize releasePlan
    (ctx : codeGenContext) =
  let destroyLabel = genericDestroyHelperLabel helperLabel in
  match
    FixedBlockDestruction.makeFunction destroyLabel payloadSize releasePlan
  with
  | Some func -> (
      let allocated =
        RegisterAllocation.allocateRegisters Platform.ARM64 func
      in
      let allocated =
        {
          allocated with
          LIR.usedCalleeSaved =
            preservationRegisters allocated @ allocated.LIR.usedCalleeSaved;
        }
      in
      match
        ARM64Functions.convertFunction ~runtimeHelper:true [] ctx allocated
      with
      | Ok body -> body
      | Error error ->
          Crash.crash
            ("ARM64 LIR destruction helper generation failed for " ^ helperLabel
           ^ ": " ^ error))
  | None -> (
      let helperCtx =
        { ctx with functionName = destroyLabel; instructionSite = "root" }
      in
      match
        ARM64EmitReferenceCounts.emitGenericDestroy helperCtx payloadSize
          releasePlan
      with
      | Ok body ->
          [
            Symbolic.Label destroyLabel;
            Symbolic.STP_pre (Symbolic.X0, Symbolic.X30, Symbolic.SP, -16);
          ]
          @ body
          @ [
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X30, Symbolic.SP, 16);
              Symbolic.RET;
            ]
      | Error error ->
          Crash.crash
            ("ARM64 generic destruction helper generation failed for "
           ^ helperLabel ^ ": " ^ error))

let generatePlannedGenericRefCountDecHelper helperLabel
    (spec : LIR.arm64PlannedGenericDecHelper) ctx =
  let open Symbolic in
  let payloadSize = spec.LIR.payloadSize in
  let countOffset = payloadSize land 65535 in
  let countOffset =
    if countOffset >= 32768 then countOffset - 65536 else countOffset
  in
  let doneLabel = helperLabel ^ "_done" in
  [
    Label helperLabel;
    CBZ (X0, doneLabel);
    LDR (X15, X0, countOffset);
    SUB_imm (X15, X15, 1);
    STR (X15, X0, countOffset);
    CBNZ (X15, doneLabel);
  ]
  @ generateGenericDestroyHelper helperLabel payloadSize spec.LIR.releasePlan
      ctx
  @ [ Label doneLabel; RET ]
