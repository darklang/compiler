(* GenericReferenceCounts.ml - Outline reusable fixed-layout destruction helpers. *)
open ARM64CodeGenTypes

(* The ordinary helper and the collection caller share a last-owner entry.
   Preserve the root and our caller's link register across field destruction. *)
let generateGenericDestroyHelper helperLabel payloadSize releasePlan
    (ctx : codeGenContext) =
  let destroyLabel = genericDestroyHelperLabel helperLabel in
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
        ("ARM64 generic destruction helper generation failed for " ^ helperLabel
       ^ ": " ^ error)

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

(*
   The compilation-session function cache also stores immutable generic
   release helpers. Their reserved stable label fully identifies the planned
   body; the cache separately keys target and codegen options.
*)
let plannedGenericRefCountDecHelperCacheKey helperId helperLabel :
    LIR.functionDef =
  let entry = LIR.Label "cache_entry" in
  let block = { LIR.label = entry; instrs = []; terminator = LIR.Ret } in
  {
    LIR.id = helperId;
    name = helperLabel;
    typedParams = [];
    cfg = { LIR.entry; blocks = LIR.LabelMap.singleton entry block };
    stackSize = 0;
    usedCalleeSaved = [];
    codegenFacts = None;
  }

let isPlannedGenericRefCountDecHelperCacheKey (func : LIR.functionDef) =
  Option.is_none func.LIR.codegenFacts
  && Text.startsWith func.LIR.name plannedGenericRefCountDecHelperLabelPrefix
