(* RcShapePlanning.ml - Select canonical representation shapes for ANF ownership decisions. *)
[@@@warning "-4"]

module F = RcTypeFacts

let canonicalRcType ctx typ =
  let rec canonicalize = function
    | AST.TRecord (name, []) when StringOrder.Map.mem name ctx.F.sumShapeReg ->
        AST.TSum (name, [])
    | AST.TSum (name, []) when StringOrder.Map.mem name ctx.F.sumShapeReg ->
        AST.TSum (name, [])
    | AST.TRecord (name, args) -> AST.TRecord (name, List.map canonicalize args)
    | AST.TSum (name, args) -> AST.TSum (name, List.map canonicalize args)
    | AST.TFunction (args, ret) ->
        AST.TFunction (List.map canonicalize args, canonicalize ret)
    | AST.TTuple elems -> AST.TTuple (List.map canonicalize elems)
    | AST.TList elem -> AST.TList (canonicalize elem)
    | AST.TStream elem -> AST.TStream (canonicalize elem)
    | AST.TDict (key, value) -> AST.TDict (canonicalize key, canonicalize value)
    | ( AST.TVar _ | AST.TInferenceVar _ | AST.TInt8 | AST.TInt16 | AST.TInt32
      | AST.TInt64 | AST.TInt128 | AST.TInt | AST.TUInt8 | AST.TUInt16
      | AST.TUInt32 | AST.TUInt64 | AST.TUInt128 | AST.TBool | AST.TFloat64
      | AST.TString | AST.TBlob | AST.TChar | AST.TDateTime | AST.TUnit
      | AST.TInternalRawPtr | AST.TNever ) as typ ->
        typ
  in
  canonicalize typ

let canonicalRcTypeForShape = canonicalRcType
let canonicalRcSourceType = canonicalRcType

(* Root predicates never inspect child release plans. *)
let outerShapeForType ctx typ =
  MemoryPlanning.rcOuterShapeOfTypeWithSums ctx.F.recordFields
    ctx.F.recordParams ctx.F.sumShapeReg
    (canonicalRcTypeForShape ctx typ)

let rcShapeForType ctx typ =
  MemoryPlanning.rcShapeOfTypeWithSums ctx.F.recordFields ctx.F.recordParams
    ctx.F.sumShapeReg
    (canonicalRcTypeForShape ctx typ)

let rcMetadataForTypeAndShape ctx typ shape =
  let typ = canonicalRcSourceType ctx typ in
  let releasePlan = MemoryPlanning.rcShapeReleasePlan shape in
  {
    MemoryModel.releasePlanTypeKey =
      ReleasePlanFingerprint.rcReleasePlanTypeKey typ releasePlan;
    releasePlan = Some releasePlan;
    sourceType = Some typ;
  }

let shapeNeedsManagedAliasRootPreservation ctx typ =
  MemoryPlanning.rcShapeNeedsManagedAliasRootPreservation
    (outerShapeForType ctx typ)

(*
   Calls return owned function values. Standard-library wrappers preserve that
   obligation just like user functions, and a RawTake moves the slot's owned
   function value out; only projections and aliases borrow it.
*)
let bindingNeedsAutomaticDec ctx expr typ =
  MemoryPlanning.rcShapeNeedsAutomaticBindingDec (outerShapeForType ctx typ)
  ||
  match (typ, expr) with
  | ( AST.TFunction _,
      (ANF.ClosureAlloc _ | ANF.Call _ | ANF.ClosureCall _ | ANF.RawTake _) ) ->
      true
  | _ -> false

(*
   Values whose runtime representation is known to fail the RC helper's
   dynamic-root guard, so emitting the helper call cannot affect ownership.
   Carry fixed-root metadata with the ownership obligation that created it.
   One obligation can be emitted on several return paths; deriving the same
   canonical type and recursive release plan at each use is duplicate work.
*)
let cexprProducesNonRcSentinel = function
  | ANF.Atom (ANF.StringLiteral _)
  | ANF.TypedAtom (ANF.StringLiteral _, _)
  | ANF.TypedAtom (ANF.IntLiteral (ANF.Int64 0L), AST.TList _) ->
      true
  | _ -> false
