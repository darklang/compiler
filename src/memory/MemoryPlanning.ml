[@@@warning "-4"]

(*
   MemoryPlanning.ml - ANF-independent memory representation and release contracts.
*)
open AST
open! MemoryModel
module M = StringOrder.Map
module S = StringOrder.Set

module SemanticType = struct
  type t = AST.semanticType

  let compare = AST.compareSemanticType
end

module SemanticTypeSet = Set.Make (SemanticType)
module TypeMap = Map.Make (SemanticType)

type recordRegistry = (string * AST.semanticType) list M.t

(*
   Source types with a constructible, one-word native root. Keep this list
   explicit so a future multiword representation cannot become transparent by
   default when its source type is added.
*)
let canUseTransparentSumPayload = function
  | TNever | TVar _ | TInferenceVar _ -> false
  (* A Float lives in a float register and a sum in an integer one; a sum
     that was its Float payload lost the value wherever a copy crossed the
     two (`let r = f x in (r, Wrapped r)` read 0.0). It stays boxed. *)
  | TFloat64 -> false
  | TInt8 | TInt16 | TInt32 | TInt64 | TInt128 | TInt | TUInt8 | TUInt16
  | TUInt32 | TUInt64 | TUInt128 | TBool | TDateTime | TUnit | TString | TChar
  | TBlob | TTuple _ | TRecord _ | TSum _ | TList _ | TDict _ | TStream _
  | TFunction _ | TInternalRawPtr ->
      true

let sortedPayloads (info : rcSumShapeInfo) =
  List.stable_sort
    (fun (_, left) (_, right) ->
      match (left, right) with
      | None, None -> 0
      | None, Some _ -> -1
      | Some _, None -> 1
      | Some left, Some right -> AST.compareSemanticType left right)
    info.payloads

let nullablePointerSumPayloadType (sumReg : rcSumShapeRegistry) = function
  | TSum (name, args) -> (
      match M.find_opt name sumReg with
      | Some info when List.length info.typeParams = List.length args -> (
          let subst = M.of_list (List.combine info.typeParams args) in
          match sortedPayloads info with
          | [ (_, None); (tag, Some template) ]
            when IntSet.mem tag info.unaryPayloadTags -> (
              let payload =
                match template with
                | TVar name -> (
                    match M.find_opt name subst with
                    | Some value -> value
                    | None ->
                        Crash.crash
                          ("Nullable sum payload variable '" ^ name
                         ^ "' is not declared"))
                | value -> value
              in
              match payload with
              | TString | TChar | TBlob | TInt128 | TUInt128 | TTuple _
              | TRecord _ ->
                  Some payload
              | _ -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

let isNullablePointerSumType registry typ =
  Option.is_some (nullablePointerSumPayloadType registry typ)

let isSpareImmediateSumType (sumReg : rcSumShapeRegistry) = function
  | TSum (name, args) -> (
      match M.find_opt name sumReg with
      | Some info when List.length info.typeParams = List.length args -> (
          let subst = M.of_list (List.combine info.typeParams args) in
          match sortedPayloads info with
          | [ (_, None); (tag, Some template) ]
            when IntSet.mem tag info.unaryPayloadTags -> (
              let payload =
                match template with
                | TVar name -> M.find_opt name subst
                | value -> Some value
              in
              match payload with
              | Some
                  ( TUnit | TBool | TInt8 | TUInt8 | TInt16 | TUInt16 | TInt32
                  | TUInt32 ) ->
                  true
              | _ -> false)
          | _ -> false)
      | _ -> false)
  | _ -> false

(*
   Classify a source type into its current runtime RC representation shape.
   The classifier is intentionally pure and side-effect free. Ownership
   insertion and backend helper selection use this as the source of truth for
   runtime retain/release shape decisions.
   BigInt uses tagged immediates or a limb buffer. Fixed-width 128-bit
   values are immutable two-limb blocks with the refcount after the payload.
*)
let rcShapeOfType registry typ =
  let rec classify expanding = function
    | TInt8 | TInt16 | TInt32 | TInt64 | TUInt8 | TUInt16 | TUInt32 | TUInt64
    | TBool | TFloat64 | TDateTime | TUnit | TNever | TVar _ | TInferenceVar _
      ->
        Immediate
    | TInt -> DynamicInt
    | TInt128 | TUInt128 -> FixedBlock (16, [])
    | TTuple types ->
        FixedBlock (List.length types * 8, List.map (classify expanding) types)
    | TRecord (name, _) as source -> (
        if SemanticTypeSet.mem source expanding then RecursiveNominalRef source
        else
          match M.find_opt name registry with
          | Some fields ->
              let expanding = SemanticTypeSet.add source expanding in
              FixedBlock
                ( List.length fields * 8,
                  List.map (fun (_, value) -> classify expanding value) fields
                )
          | None ->
              Crash.crash
                ("rcShapeOfType: Record type '" ^ name
               ^ "' not found in typeReg"))
    | TSum (_, []) -> Immediate
    | TSum (_, [ payload ]) ->
        BoxedSum (16, [ (8, classify expanding payload) ], [])
    | TSum _ -> BoxedSum (16, [], [])
    | TList value -> TaggedListShape (classify expanding value)
    | TStream _ -> StreamRoot
    | TDict (key, value) ->
        DictRoot (classify expanding key, classify expanding value)
    | TString | TChar -> DynamicString
    | TBlob -> DynamicBlob
    | TFunction _ -> ClosureShape []
    | TInternalRawPtr -> RawUnmanaged
  in
  classify SemanticTypeSet.empty typ

let rcShapeTypeSubstitution parameters arguments =
  if parameters = [] then M.empty
  else if List.length parameters = List.length arguments then
    M.of_list (List.combine parameters arguments)
  else
    Crash.crash
      (Printf.sprintf
         "rcShapeOfTypeWithSums: sum type argument mismatch: params=%d, args=%d"
         (List.length parameters) (List.length arguments))

let collectTypeVarsInOrder typ =
  let rec collect = function
    | TVar name | TInferenceVar (_, name) -> [ name ]
    | TTuple types | TRecord (_, types) | TSum (_, types) ->
        List.concat_map collect types
    | TList value | TStream value -> collect value
    | TDict (key, value) -> collect key @ collect value
    | TFunction (parameters, result) ->
        List.concat_map collect parameters @ collect result
    | _ -> []
  in
  let _, values =
    List.fold_left
      (fun (seen, values) value ->
        if S.mem value seen then (seen, values)
        else (S.add value seen, value :: values))
      (S.empty, []) (collect typ)
  in
  List.rev values

let inferredRecordTypeParamsRegistry registry =
  M.map
    (fun fields ->
      let _, values =
        List.fold_left
          (fun (seen, values) value ->
            if S.mem value seen then (seen, values)
            else (S.add value seen, value :: values))
          (S.empty, [])
          (List.concat_map (fun (_, typ) -> collectTypeVarsInOrder typ) fields)
      in
      List.rev values)
    registry

(* Native release planning uses the order of first occurrence in fields,
   which can differ from the declared order used during typed lowering.
   Derive it with the fields so a new declaration only adds its own entry. *)
type releaseTypes = {
  recordFields : recordRegistry;
  inferredParams : string list M.t;
  sumShapes : rcSumShapeRegistry;
}

let prepareReleaseTypes recordFields sumShapes =
  let inferredParams = inferredRecordTypeParamsRegistry recordFields in
  { recordFields; inferredParams; sumShapes }

let emptyReleaseTypes = prepareReleaseTypes M.empty M.empty

let overlayReleaseTypes base overlay =
  let merge original additions = M.fold M.add additions original in
  {
    recordFields = merge base.recordFields overlay.recordFields;
    inferredParams = merge base.inferredParams overlay.inferredParams;
    sumShapes = merge base.sumShapes overlay.sumShapes;
  }

let rec applyRcShapeTypeSubstitution subst typ =
  match typ with
  | TVar name | TInferenceVar (_, name) ->
      Option.value (M.find_opt name subst) ~default:typ
  | TTuple values ->
      TTuple (List.map (applyRcShapeTypeSubstitution subst) values)
  | TRecord (name, values) ->
      TRecord (name, List.map (applyRcShapeTypeSubstitution subst) values)
  | TSum (name, values) ->
      TSum (name, List.map (applyRcShapeTypeSubstitution subst) values)
  | TList value -> TList (applyRcShapeTypeSubstitution subst value)
  | TStream value -> TStream (applyRcShapeTypeSubstitution subst value)
  | TDict (key, value) ->
      TDict
        ( applyRcShapeTypeSubstitution subst key,
          applyRcShapeTypeSubstitution subst value )
  | TFunction (parameters, result) ->
      TFunction
        ( List.map (applyRcShapeTypeSubstitution subst) parameters,
          applyRcShapeTypeSubstitution subst result )
  | _ -> typ

type nestedShape = Inline | UseHelper

(* A plan belongs to one concrete set of declarations. Keeping the inputs
   with the decisions prevents a local redefinition or a change in record
   parameter order from reusing a decision from another registry. *)
type shapePlan = {
  records : recordRegistry;
  parameters : string list M.t;
  sums : rcSumShapeRegistry;
  nested : nestedShape TypeMap.t;
}

let shapePlan records parameters sums =
  { records; parameters; sums; nested = TypeMap.empty }

let sumShapes plan = plan.sums

let fieldTypes
    { records = registry; parameters = recordParams; sums = sumReg; _ } =
  (* The types a value's fields hold, as written in the type graph. *)
  let rec fieldTypes = function
    | TRecord (name, args) -> (
        match (M.find_opt name registry, M.find_opt name recordParams) with
        | Some fields, Some parameters ->
            let subst = rcShapeTypeSubstitution parameters args in
            List.map
              (fun (_, value) -> applyRcShapeTypeSubstitution subst value)
              fields
        | _ when M.mem name sumReg -> fieldTypes (TSum (name, args))
        | _ -> [])
    | TSum (name, args) -> (
        match M.find_opt name sumReg with
        | Some info ->
            let subst = rcShapeTypeSubstitution info.typeParams args in
            List.filter_map
              (fun (_, value) ->
                Option.map (applyRcShapeTypeSubstitution subst) value)
              info.payloads
        | None when M.mem name registry -> fieldTypes (TRecord (name, args))
        | None -> [])
    | TTuple types -> types
    | TList value -> [ value ]
    | TDict (key, value) -> [ key; value ]
    | _ -> []
  in
  fieldTypes

(* Bound both walks for types whose arguments grow on each recursive edge. *)
let searchDepth = 64

(* Whether a nominal type can reach itself through its fields, in a type
   graph big enough that spelling it out at each occurrence costs more than
   a helper call: small graphs stay inline, as before. *)
let cyclic fieldTypes target =
  let seen = Hashtbl.create 64 in
  let found = ref false in
  let rec visit depth typ =
    if typ = target then found := true
    else if depth < searchDepth && not (Hashtbl.mem seen typ) then (
      Hashtbl.replace seen typ ();
      List.iter (visit (depth + 1)) (fieldTypes typ))
  in
  List.iter (visit 0) (fieldTypes target);
  !found && Hashtbl.length seen > 16

(* Whether a nominal type's own shape is a heap block (a record, or a sum
   with payloads that is none of the special representations below). *)
let rec heapBlock registry (sumReg : rcSumShapeRegistry) = function
  | TRecord (name, args) ->
      M.mem name registry
      || (M.mem name sumReg && heapBlock registry sumReg (TSum (name, args)))
  | TSum (name, args) as source -> (
      match M.find_opt name sumReg with
      | None -> M.mem name registry
      | Some info ->
          let subst = rcShapeTypeSubstitution info.typeParams args in
          let concrete value = applyRcShapeTypeSubstitution subst value in
          let transparent =
            match info.payloads with
            | [ (tag, Some value) ] when IntSet.mem tag info.unaryPayloadTags ->
                canUseTransparentSumPayload (concrete value)
            | _ -> false
          in
          let spareList =
            match sortedPayloads info with
            | [ (_, None); (tag, Some value) ]
              when IntSet.mem tag info.unaryPayloadTags -> (
                match concrete value with TList _ -> true | _ -> false)
            | _ -> false
          in
          (not transparent)
          && Option.is_none (nullablePointerSumPayloadType sumReg source)
          && (not spareList)
          && (not (isSpareImmediateSumType sumReg source))
          && List.exists (fun (_, value) -> Option.is_some value) info.payloads)
  | _ -> false

let nestedShape plan fields source =
  if cyclic fields source && heapBlock plan.records plan.sums source then
    UseHelper
  else Inline

(* Collect only the nominal roots of value shapes. A function's arguments
   and a stream's elements are not fields of their runtime representation. *)
let rec addShapeRoot roots = function
  | (TRecord _ | TSum _) as typ -> SemanticTypeSet.add typ roots
  | TList typ -> addShapeRoot roots typ
  | TDict (key, value) -> addShapeRoot (addShapeRoot roots key) value
  | TTuple types -> List.fold_left addShapeRoot roots types
  | _ -> roots

(* Only nested nominal types need a decision. A top-level value always
   expands its own shape, even if a field of that type uses a helper. *)
let planRecursion plan roots =
  let fields = fieldTypes plan in
  let rec visit depth nested typ =
    match typ with
    | TRecord _ | TSum _ ->
        if depth >= searchDepth || TypeMap.mem typ nested then nested
        else
          let decision = nestedShape plan fields typ in
          List.fold_left
            (visit (depth + 1))
            (TypeMap.add typ decision nested)
            (fields typ)
    | TTuple _ | TList _ | TDict _ ->
        List.fold_left (visit depth) nested (fields typ)
    | _ -> nested
  in
  let nested =
    SemanticTypeSet.fold
      (fun root nested ->
        if TypeMap.mem root nested then nested
        else List.fold_left (visit 0) nested (fields root))
      roots plan.nested
  in
  { plan with nested }

(*
   Classify a source type using record metadata and optional named-sum metadata.
   Bare nominal references are parsed before constructor
   metadata is available. Classify the equivalent internal sum
   spelling here so recursive JSON trees retain correctly.
   These canonical buffers share a header; the
   dynamic-int operation also skips the zero word.
*)
let plannedShape ~shallow plan typ =
  let { records = registry; parameters = recordParams; sums = sumReg; nested } =
    plan
  in
  let useHelper source =
    match TypeMap.find_opt source nested with
    | Some UseHelper -> true
    | Some Inline -> false
    (* One-off queries and types introduced during lowering have no SSA plan. *)
    | None -> nestedShape plan (fieldTypes plan) source = UseHelper
  in
  let rec classify expanding = function
    (* Inside another type, a type that can contain itself is released by its
       own helper rather than spelled out again: expanding every occurrence
       grows with the number of paths through a shared type graph. *)
    | (TRecord _ | TSum _) as source
      when (not (SemanticTypeSet.is_empty expanding))
           && (not (SemanticTypeSet.mem source expanding))
           && useHelper source ->
        RecursiveNominalRef source
    | typ -> classifyNode expanding typ
  and classifyNode expanding = function
    | TTuple types ->
        FixedBlock (List.length types * 8, List.map (child expanding) types)
    | TRecord (name, args) as source -> (
        if SemanticTypeSet.mem source expanding then RecursiveNominalRef source
        else
          match M.find_opt name registry with
          | Some fields ->
              let parameters =
                match M.find_opt name recordParams with
                | Some values -> values
                | None ->
                    Crash.crash
                      ("rcShapeOfTypeWithSums: Record metadata '" ^ name
                     ^ "' not found")
              in
              let subst = rcShapeTypeSubstitution parameters args in
              let expanding = SemanticTypeSet.add source expanding in
              FixedBlock
                ( List.length fields * 8,
                  List.map
                    (fun (_, value) ->
                      child expanding (applyRcShapeTypeSubstitution subst value))
                    fields )
          | None when M.mem name sumReg ->
              classify expanding (TSum (name, args))
          | None ->
              Crash.crash
                ("rcShapeOfTypeWithSums: Record type '" ^ name
               ^ "' not found in typeReg"))
    | TSum (name, args) as source -> (
        if SemanticTypeSet.mem source expanding then RecursiveNominalRef source
        else
          match M.find_opt name sumReg with
          | Some info -> (
              let subst = rcShapeTypeSubstitution info.typeParams args in
              let expanding = SemanticTypeSet.add source expanding in
              let concrete value = applyRcShapeTypeSubstitution subst value in
              let transparent =
                match info.payloads with
                | [ (tag, Some value) ]
                  when IntSet.mem tag info.unaryPayloadTags ->
                    let value = concrete value in
                    if canUseTransparentSumPayload value then
                      Some (classify expanding value)
                    else None
                | _ -> None
              in
              let nullable =
                if Option.is_some transparent then None
                else
                  match nullablePointerSumPayloadType sumReg source with
                  | Some (TString | TChar | TBlob) -> Some DynamicInt
                  | Some value -> Some (classify expanding (concrete value))
                  | None -> None
              in
              let spareList =
                if Option.is_some transparent || Option.is_some nullable then
                  None
                else
                  match sortedPayloads info with
                  | [ (_, None); (tag, Some value) ]
                    when IntSet.mem tag info.unaryPayloadTags -> (
                      match concrete value with
                      | TList _ as value -> Some (classify expanding value)
                      | _ -> None)
                  | _ -> None
              in
              let chosen =
                match transparent with
                | Some _ -> transparent
                | None -> (
                    match nullable with Some _ -> nullable | None -> spareList)
              in
              match chosen with
              | Some value -> value
              | None when isSpareImmediateSumType sumReg source -> Immediate
              | None
                when List.exists
                       (fun (_, value) -> Option.is_some value)
                       info.payloads ->
                  let variants =
                    List.map
                      (fun (tag, value) ->
                        ({
                           tag;
                           fieldShapes =
                             (match value with
                             | None -> []
                             | Some value ->
                                 [ (8, child expanding (concrete value)) ]);
                         }
                          : rcBoxedSumVariantShape))
                      info.payloads
                  in
                  BoxedSum
                    ( 16,
                      List.concat_map
                        (fun (value : rcBoxedSumVariantShape) ->
                          value.fieldShapes)
                        variants,
                      variants )
              | None -> Immediate)
          | None when M.mem name registry ->
              classify expanding (TRecord (name, args))
          | None ->
              Crash.crash
                ("rcShapeOfTypeWithSums: Sum type '" ^ name
               ^ "' not found in sumReg"))
    | TList value -> TaggedListShape (child expanding value)
    | TStream _ -> StreamRoot
    | TDict (key, value) -> DictRoot (child expanding key, child expanding value)
    | TFunction _ -> ClosureShape []
    | TString | TChar -> DynamicString
    | TInt -> DynamicInt
    | TInt128 | TUInt128 -> FixedBlock (16, [])
    | TBlob -> DynamicBlob
    | TInternalRawPtr -> RawUnmanaged
    | TInt8 | TInt16 | TInt32 | TInt64 | TUInt8 | TUInt16 | TUInt32 | TUInt64
    | TBool | TFloat64 | TDateTime | TUnit | TNever | TVar _ | TInferenceVar _
      ->
        Immediate
  and child expanding typ =
    if shallow then Immediate else classify expanding typ
  in
  classify SemanticTypeSet.empty typ

let rcShapeOfTypeWithSums records params sums =
  plannedShape ~shallow:false (shapePlan records params sums)

(*
   Only the outermost shape, with Immediate for everything inside it: enough
   to ask how a value of the type is stored, without expanding the whole type.
*)
let rcOuterShapeOfTypeWithSums records params sums =
  plannedShape ~shallow:true (shapePlan records params sums)

(*
   True when a runtime shape can own managed memory that must be released when
   an owning binding leaves scope.
*)
let rcShapeNeedsOwnedScopeRelease = function
  | Immediate | StaticString | RawUnmanaged -> false
  | _ -> true

(*
   True when a shape is managed through a fixed-size or tagged RC root rather
   than a dynamic-buffer helper or an unmanaged representation.
*)
let rcShapeIsRootManaged = function
  | FixedBlock _ | StreamRoot | BoxedSum _ | RecursiveNominalRef _
  | TaggedListShape _ | DictRoot _ | ClosureShape _ ->
      true
  | _ -> false

(*
   True when releasing a value of this shape can require walking owned payload
   fields, captures, list leaves, or dict leaf entries in addition to releasing
   the root allocation itself.
*)
let rcShapeNeedsRecursiveRelease = function
  | FixedBlock (_, fields) | ClosureShape fields ->
      List.exists rcShapeNeedsOwnedScopeRelease fields
  | StreamRoot | RecursiveNominalRef _ -> true
  | BoxedSum (_, fields, _) ->
      List.exists (fun (_, value) -> rcShapeNeedsOwnedScopeRelease value) fields
  | TaggedListShape value -> rcShapeNeedsOwnedScopeRelease value
  | DictRoot (key, value) ->
      rcShapeNeedsOwnedScopeRelease key || rcShapeNeedsOwnedScopeRelease value
  | _ -> false

(*
   Dispatch kind for fixed-size/tagged RC roots. Dynamic buffers use their own
   string/bytes operations, so they intentionally do not have a root kind here.
*)
let rcShapeRootKind = function
  | FixedBlock _ | BoxedSum _ | RecursiveNominalRef _ -> Some GenericHeap
  | StreamRoot -> Some StreamHeap
  | TaggedListShape _ -> Some TaggedList
  | DictRoot _ -> Some DictHeap
  | ClosureShape _ -> Some ClosureHeap
  | _ -> None

(*
   Payload size for fixed-size/tagged RC roots.
*)
let rcShapePayloadSize = function
  | FixedBlock (size, _) | BoxedSum (size, _, _) -> Some size
  | StreamRoot | TaggedListShape _ -> Some 24
  | RecursiveNominalRef _ -> Some 16
  | DictRoot _ -> Some 8
  | ClosureShape _ -> Some 0
  | _ -> None

(*
   Storage class for deciding whether a value is unmanaged, managed by a
   dynamic-buffer helper, or managed by a fixed/tagged RC root helper.
*)
let rcShapeStorageClass shape =
  match shape with
  | DynamicString -> ManagedDynamicBuffer DynamicStringBuffer
  | DynamicBlob -> ManagedDynamicBuffer DynamicBlobBuffer
  | DynamicInt -> ManagedDynamicBuffer DynamicIntBuffer
  | _ -> (
      match (rcShapePayloadSize shape, rcShapeRootKind shape) with
      | Some size, Some kind -> ManagedRcRoot (size, kind)
      | _ -> UnmanagedStorage)

(*
   True when a value is represented by an RC root whose ownership can be
   transferred to another aggregate or helper call.
*)
let rcShapeIsOwnershipTransferRoot shape =
  match rcShapeStorageClass shape with ManagedRcRoot _ -> true | _ -> false

(*
   Retain operation for an owned or borrowed value of the given shape.
*)
let rcShapeRetainOperation shape =
  match rcShapeStorageClass shape with
  | ManagedDynamicBuffer operation -> Some operation
  | ManagedRcRoot (size, kind) -> Some (FixedSizeRoot (size, kind))
  | UnmanagedStorage -> None

(*
   Release operation for an owned value of the given shape.
*)
let rcShapeReleaseOperation shape =
  if rcShapeNeedsOwnedScopeRelease shape then rcShapeRetainOperation shape
  else None

(*
   True when a borrowed value of this shape needs a retain before it can be
   returned or otherwise materialized as a new owned value.
*)
let rcShapeNeedsBorrowedRetain shape =
  Option.is_some (rcShapeRetainOperation shape)

(*
   True when a normal owning binding of this shape should receive an automatic
   decrement from RC insertion. Closure roots are handled by closure-producing
   expressions so aliases of function-typed values do not double-release.
*)
let rcShapeNeedsAutomaticBindingDec = function
  | ClosureShape _ -> false
  | shape -> rcShapeNeedsOwnedScopeRelease shape

(*
   True when a borrowed alias of this shape carries a managed root identity
   that should be preserved by type inference. Closure aliases are excluded
   because closure-producing expressions own their lifetime separately.
*)
let rcShapeNeedsManagedAliasRootPreservation shape =
  match rcShapeStorageClass shape with
  | ManagedRcRoot (_, ClosureHeap) -> false
  | ManagedRcRoot _ -> true
  | _ -> false

(*
   Release plan for a value with the given runtime shape.
*)
let rec rcShapeReleasePlan shape =
  let atOffsets fields =
    List.filter_map
      (fun (offset, shape) ->
        match rcShapeReleasePlan shape with
        | NoReleasePlan -> None
        | plan -> Some (FieldRelease (offset, plan)))
      fields
  in
  let fieldPlans fields =
    atOffsets (List.mapi (fun index value -> (index * 8, value)) fields)
  in
  let payload = function
    | FixedBlock (size, fields) ->
        FixedBlockPayloadRelease (size, fieldPlans fields)
    | StreamRoot ->
        FixedBlockPayloadRelease
          (24, fieldPlans [ Immediate; ClosureShape []; ClosureShape [] ])
    | BoxedSum (size, fields, shapes) ->
        let variants =
          List.map
            (fun (variant : rcBoxedSumVariantShape) ->
              ({
                 tag = variant.tag;
                 fieldReleases = atOffsets variant.fieldShapes;
               }
                : rcBoxedSumVariantRelease))
            shapes
        in
        let fields =
          if
            sharesElements fields
              (List.concat_map
                 (fun (variant : rcBoxedSumVariantShape) -> variant.fieldShapes)
                 shapes)
          then
            List.concat_map
              (fun (variant : rcBoxedSumVariantRelease) ->
                variant.fieldReleases)
              variants
          else atOffsets fields
        in
        BoxedSumPayloadRelease (size, fields, variants)
    | TaggedListShape value ->
        TaggedListPayloadRelease (rcShapeReleasePlan value)
    | DictRoot (key, value) ->
        DictPayloadRelease (rcShapeReleasePlan key, rcShapeReleasePlan value)
    | ClosureShape fields -> ClosurePayloadRelease (fieldPlans fields)
    | _ -> NoPayloadRelease
  in
  match rcShapeStorageClass shape with
  | ManagedRcRoot (size, kind) -> (
      match shape with
      | RecursiveNominalRef typ -> RecursiveRelease typ
      | _ -> RootRelease (size, kind, payload shape))
  | UnmanagedStorage -> NoReleasePlan
  | ManagedDynamicBuffer operation -> DynamicBufferRelease operation

(*
   Release plan for a source type using the current representation registry.
*)
let rcReleasePlanOfType registry typ =
  rcShapeReleasePlan (rcShapeOfType registry typ)

let releaseShape types typ =
  rcShapeOfTypeWithSums types.recordFields types.inferredParams types.sumShapes
    typ

let releasePlan types typ = rcShapeReleasePlan (releaseShape types typ)

let rcReleasePlanOfTypeWithSums registry sums typ =
  releasePlan (prepareReleaseTypes registry sums) typ

(*
   Collect the concrete recursive nominal roots referenced by a finite release plan.
*)
let rec recursiveReleaseTypes plan =
  let fromFields fields =
    List.fold_left
      (fun result (FieldRelease (_, plan)) ->
        SemanticTypeSet.union result (recursiveReleaseTypes plan))
      SemanticTypeSet.empty fields
  in
  match plan with
  | RecursiveRelease typ -> SemanticTypeSet.singleton typ
  | RootRelease (_, _, FixedBlockPayloadRelease (_, fields))
  | RootRelease (_, _, BoxedSumPayloadRelease (_, fields, _))
  | RootRelease (_, _, ClosurePayloadRelease fields) ->
      fromFields fields
  | RootRelease (_, _, TaggedListPayloadRelease value) ->
      recursiveReleaseTypes value
  | RootRelease (_, _, DictPayloadRelease (key, value)) ->
      SemanticTypeSet.union
        (recursiveReleaseTypes key)
        (recursiveReleaseTypes value)
  | RootRelease (_, _, NoPayloadRelease)
  | DynamicBufferRelease _ | NoReleasePlan ->
      SemanticTypeSet.empty
