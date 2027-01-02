(* RcCleanup.ml - Plan retain/release placement and preserve cleanup across tail calls. *)
[@@@warning "-4"]

module A = ANF
module F = RcTypeFacts
module S = RcShapePlanning
module P = MemoryPlanning

type returnDec =
  A.tempId
  * AST.semanticType
  * MemoryModel.rcShape
  * MemoryModel.rcKind option
  * MemoryModel.rcMetadata option
  * bool

let createReturnDec ctx id typ shape kind =
  let metadata =
    match P.rcShapeReleaseOperation shape with
    | Some (MemoryModel.FixedSizeRoot _) ->
        Some (S.rcMetadataForTypeAndShape ctx typ shape)
    | Some MemoryModel.DynamicStringBuffer
    | Some MemoryModel.DynamicBlobBuffer
    | Some MemoryModel.DynamicIntBuffer
    | None ->
        None
  in
  ( id,
    typ,
    shape,
    kind,
    metadata,
    P.isNullablePointerSumType (MemoryPlanning.sumShapes ctx.F.shapes) typ )

(*
   The Int buffer operation shares String's header but skips zero.
*)
let retainExprForShape ctx id typ shape =
  match P.rcShapeRetainOperation shape with
  | Some MemoryModel.DynamicStringBuffer ->
      if P.isNullablePointerSumType (MemoryPlanning.sumShapes ctx.F.shapes) typ
      then A.RefCountIncInt (A.Var id)
      else A.RefCountIncString (A.Var id)
  | Some MemoryModel.DynamicIntBuffer -> A.RefCountIncInt (A.Var id)
  | Some MemoryModel.DynamicBlobBuffer -> A.RefCountIncBlob (A.Var id)
  | Some (MemoryModel.FixedSizeRoot (size, kind)) ->
      A.RefCountInc
        (A.Var id, size, kind, Some (S.rcMetadataForTypeAndShape ctx typ shape))
  | None ->
      Crash.crash
        ("retainExprForShape: type '"
        ^ StructuralFormat.semanticType typ
        ^ "' does not have an RC retain operation")

(*
   Nullable sums use the zero-safe dynamic-buffer operation.
*)
let releaseExprForShape id typ shape kind metadata nullable =
  match P.rcShapeReleaseOperation shape with
  | Some MemoryModel.DynamicStringBuffer ->
      if nullable then A.RefCountDecInt (A.Var id)
      else A.RefCountDecString (A.Var id)
  | Some MemoryModel.DynamicIntBuffer -> A.RefCountDecInt (A.Var id)
  | Some MemoryModel.DynamicBlobBuffer -> A.RefCountDecBlob (A.Var id)
  | Some (MemoryModel.FixedSizeRoot (size, defaultKind)) ->
      let metadata =
        match metadata with
        | Some metadata -> metadata
        | None ->
            Crash.crash
              ("releaseExprForShape: fixed-size type '"
              ^ StructuralFormat.semanticType typ
              ^ "' is missing RC metadata")
      in
      A.RefCountDec
        (A.Var id, size, Option.value ~default:defaultKind kind, Some metadata)
  | None ->
      Crash.crash
        ("releaseExprForShape: type '"
        ^ StructuralFormat.semanticType typ
        ^ "' does not have an RC release operation")
