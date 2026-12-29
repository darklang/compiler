(*
   CleanupTests.ml - Verify alias transfers and cleanup ordering across SSA blocks.
*)
[@@@warning "-4-42"]

open Dark_compiler
open ANF
open MemoryModel
module M = StringOrder.Map
module T = RcTypeFacts.TempMap
module TS = RcValueFacts.TempSet

let ( let* ) = Result.bind
let require condition error = if condition then Ok () else Error error

let functionRegistry entries =
  List.map
    (fun (name, typ) -> (TestIds.functionIdForName name, (name, typ)))
    entries
  |> FunctionIdMap.ofList

let context funcReg : RcTypeFacts.typeContext =
  {
    RcTypeFacts.typeReg = M.empty;
    variantLookup = M.empty;
    sumShapeReg = M.empty;
    funcReg;
    funcParams = M.empty;
    tempTypes = T.empty;
    closureFuncs = T.empty;
    recordFields = StringOrder.Map.empty;
    recordParams = StringOrder.Map.empty;
  }

let functionWith name typedParams returnType body : LoweringCode.definition =
  {
    LoweringCode.id = TestIds.functionIdForName name;
    name;
    typedParams;
    returnType;
    returnOwnership = OwnedReturn;
    body;
  }

let transform ctx func =
  match SSAOwnershipTestHelpers.transform ctx func with
  | Ok func -> func
  | Error message -> Crash.crash ("SSA cleanup fixture: " ^ message)

let param id typ : ANF.typedParam = { ANF.id; typ }
let int n = IntLiteral (Int64 n)
let call name args = Call (TestIds.functionIdForName name, args)

let hasDecAfterNonSelfTailCall funcName func =
  let rec followsCall = function
    | (_, TailCall (target, _))
      :: (_, (RefCountDec _ | RefCountDecString _))
      :: _
      when target <> funcName ->
        true
    | _ :: rest -> followsCall rest
    | [] -> false
  in
  List.exists
    (fun (operations, _) -> followsCall operations)
    (SSAOwnershipTestHelpers.returningPaths func)

let hasOperation = SSAOwnershipTestHelpers.hasOperation
let hasRefCountIncForTemp = SSAOwnershipTestHelpers.hasRefCountIncForTemp
let hasRefCountDecForTemp = SSAOwnershipTestHelpers.hasRefCountDecForTemp

let countRefCountIncsForTemps targets (func : SSAANF.functionDef) =
  SSAANF.LabelMap.fold
    (fun _ (block : SSAANF.block) total ->
      List.fold_left
        (fun count -> function
          | _, RefCountInc (Var id, _, _, _) when TS.mem id targets -> count + 1
          | _ -> count)
        total block.SSAANF.operations)
    func.SSAANF.blocks 0

let hasRawSlotInitForValue target =
  hasOperation (function
    | RawSlotInit (_, _, Var id, _) when id = target -> true
    | _ -> false)

let hasRawWriteWordForValue target =
  hasOperation (function
    | RawWriteWord (_, _, Var id) when id = target -> true
    | _ -> false)

let hasStringRetainForTemp target =
  hasOperation (function
    | RefCountIncString (Var id) when id = target -> true
    | _ -> false)

let hasStringReleaseForTemp target =
  hasOperation (function
    | RefCountDecString (Var id) when id = target -> true
    | _ -> false)

let rawSlotTransferTestFunction valueType usesValueAfterSlot =
  let listType = AST.TList valueType in
  let ctx =
    context
      (functionRegistry
         [
           ("makeValue", AST.TFunction ([], valueType));
           ("observeValue", AST.TFunction ([ valueType ], AST.TUnit));
           ("makeList", AST.TFunction ([], listType));
         ])
  in
  let value = TempId 0
  and ptr = TempId 1
  and slot = TempId 2
  and count = TempId 3
  and tagged = TempId 4
  and list = TempId 5
  and observed = TempId 6
  and alternateTagged = TempId 7
  and alternateList = TempId 8 in
  let listReturn tagged list =
    LoweringCode.let_
      ( tagged,
        Prim (BitOr, Var ptr, int 2L),
        LoweringCode.let_
          ( list,
            TypedAtom (Var tagged, listType),
            LoweringCode.return (Var list) ) )
  in
  let tail =
    if usesValueAfterSlot then listReturn tagged list
    else
      LoweringCode.branch
        ( BoolLiteral true,
          listReturn tagged list,
          listReturn alternateTagged alternateList )
  in
  let after =
    if usesValueAfterSlot then
      LoweringCode.let_ (observed, call "observeValue" [ Var value ], tail)
    else tail
  in
  let body =
    LoweringCode.let_
      ( value,
        call "makeValue" [],
        LoweringCode.let_
          ( ptr,
            RawAlloc (int 16L),
            LoweringCode.let_
              ( slot,
                RawSlotInit (Var ptr, int 0L, Var value, valueType),
                LoweringCode.let_
                  (count, RawWriteWord (Var ptr, int 8L, int 1L), after) ) ) )
  in
  (ctx, functionWith "makeList" [] listType body, value)

let testFreshOwnedValueTransfersIntoRawSlot () =
  let ctx, func, value = rawSlotTransferTestFunction AST.TString false in
  let body = transform ctx func in
  let* () =
    require
      (not (hasRawSlotInitForValue value body))
      "Fresh raw-slot payload should not retain a copied ownership edge"
  in
  let* () =
    require
      (hasRawWriteWordForValue value body)
      "Fresh raw-slot payload should move its owned edge with an unmanaged \
       store"
  in
  require
    (not (hasStringReleaseForTemp value body))
    "Raw-slot ownership transfer should remove the producer's pending release"

let testRawSlotRetainsValueUsedAfterInitialization () =
  let ctx, func, value = rawSlotTransferTestFunction AST.TString true in
  let body = transform ctx func in
  let* () =
    require
      (hasRawSlotInitForValue value body)
      "Raw slot must retain a payload that remains in use after initialization"
  in
  require
    (hasStringReleaseForTemp value body)
    "Raw-slot payload used afterward must keep the producer's pending release"

let testRawSlotRetainsFreshStreamValue () =
  let ctx, func, value =
    rawSlotTransferTestFunction (AST.TStream AST.TInt64) false
  in
  let body = transform ctx func in
  let* () =
    require
      (hasRawSlotInitForValue value body)
      "Fresh Stream raw-slot payload must keep the retain that establishes its \
       first owned edge"
  in
  require
    (hasRefCountDecForTemp value body)
    "Fresh Stream raw-slot payload must retain its local pending release"

let testBranchLocalTempReuseUsesCurrentTypeContext () =
  let listType = AST.TList (AST.TTuple [ AST.TInt64; AST.TFloat64 ]) in
  let expected = AST.TTuple [ AST.TInt64; listType ] in
  let condition = TempId 0 and payload = TempId 1 and wrapper = TempId 2 in
  let branch value =
    LoweringCode.let_
      ( payload,
        value,
        LoweringCode.let_
          ( wrapper,
            TupleAlloc [ int 0L; Var payload ],
            LoweringCode.return (int 0L) ) )
  in
  let func =
    functionWith "branchLocalTypeContext"
      [ param condition AST.TBool ]
      AST.TInt64
      (LoweringCode.branch
         ( Var condition,
           branch (Atom (int 1L)),
           branch (TypedAtom (int 0L, listType)) ))
  in
  let transformed = transform (context FunctionIdMap.empty) func in
  require
    (hasOperation
       (function
         | RefCountDec (_, _, _, Some { sourceType = Some actual; _ }) ->
             actual = expected
         | _ -> false)
       transformed)
    ("Expected cleanup for the freshened branch-local wrapper type "
    ^ StructuralFormat.semanticType expected)

let childType = AST.TTuple [ AST.TInt64 ]

let aggregateContext name params result =
  context
    (functionRegistry
       [
         ("makeChild", AST.TFunction ([], childType));
         (name, AST.TFunction (params, result));
       ])

let aliasTransfer typed =
  let outerType = AST.TTuple [ childType ] in
  let child = TempId 0 and alias = TempId 1 and outer = TempId 2 in
  let body =
    LoweringCode.let_
      ( child,
        call "makeChild" [],
        LoweringCode.let_
          ( alias,
            (if typed then TypedAtom (Var child, childType)
             else Atom (Var child)),
            LoweringCode.let_
              (outer, TupleAlloc [ Var alias ], LoweringCode.return (Var outer))
          ) )
  in
  let transformed =
    transform
      (aggregateContext "wrapChild" [] outerType)
      (functionWith "wrapChild" [] outerType body)
  in
  (transformed, child, alias)

let testReturnedAggregateTransfersOwnedValueThroughAlias () =
  let body, child, alias = aliasTransfer false in
  let* () =
    require
      (not (hasRefCountIncForTemp alias body))
      "Returned aggregate should adopt owned value through a pure alias \
       without retaining it"
  in
  require
    (not (hasRefCountDecForTemp child body))
    "Returned aggregate alias transfer should remove the original owner's \
     pending release"

let testReturnedAggregateTransfersOwnedValueThroughTypedAlias () =
  let body, child, alias = aliasTransfer true in
  let* () =
    require
      (not (hasRefCountIncForTemp alias body))
      "Returned aggregate should adopt owned value through a typed alias \
       without retaining it"
  in
  require
    (not (hasRefCountDecForTemp child body))
    "Returned aggregate typed-alias transfer should remove the original \
     owner's pending release"

let testReturnedAggregateRetainsOwnershipProducingStreamAlias () =
  let streamType = AST.TStream AST.TInt64 in
  let outerType = AST.TTuple [ streamType ] in
  let ptr = TempId 0 and stream = TempId 1 and outer = TempId 2 in
  let body =
    LoweringCode.let_
      ( ptr,
        RawAlloc (int 32L),
        LoweringCode.let_
          ( stream,
            TypedAtom (Var ptr, streamType),
            LoweringCode.let_
              (outer, TupleAlloc [ Var stream ], LoweringCode.return (Var outer))
          ) )
  in
  let ctx =
    context (functionRegistry [ ("wrapStream", AST.TFunction ([], outerType)) ])
  in
  require
    (hasRefCountIncForTemp stream
       (transform ctx (functionWith "wrapStream" [] outerType body)))
    "RawPtr-to-Stream creates ownership at the aggregate boundary and must \
     retain the Stream alias"

let testReturnedAggregateTransfersOwnedValueAfterBorrowedUse () =
  let outerType = AST.TTuple [ childType; AST.TInt64 ] in
  let child = TempId 0
  and alias = TempId 1
  and inspected = TempId 2
  and outer = TempId 3 in
  let ctx =
    context
      (functionRegistry
         [
           ("makeChild", AST.TFunction ([], childType));
           ("inspectChild", AST.TFunction ([ childType ], AST.TInt64));
           ("wrapChild", AST.TFunction ([], outerType));
         ])
  in
  let body =
    LoweringCode.let_
      ( child,
        call "makeChild" [],
        LoweringCode.let_
          ( alias,
            Atom (Var child),
            LoweringCode.let_
              ( inspected,
                call "inspectChild" [ Var alias ],
                LoweringCode.let_
                  ( outer,
                    TupleAlloc [ Var alias; Var inspected ],
                    LoweringCode.return (Var outer) ) ) ) )
  in
  let body = transform ctx (functionWith "wrapChild" [] outerType body) in
  let* () =
    require
      (not (hasRefCountIncForTemp alias body))
      "Returned aggregate should adopt an owned value after its earlier \
       borrowed uses"
  in
  require
    (not (hasRefCountDecForTemp child body))
    "Borrowed uses before returned aggregate transfer should not preserve the \
     owner's release"

let branchTransfer every =
  let outerType = AST.TTuple [ childType ] in
  let condition = TempId 0 and child = TempId 1 in
  let thenOuter, elseOuter =
    if every then (TempId 2, TempId 3) else (TempId 3, TempId 4)
  in
  let branch target value =
    LoweringCode.let_
      (target, TupleAlloc [ Var value ], LoweringCode.return (Var target))
  in
  let other =
    if every then branch elseOuter child
    else
      LoweringCode.let_
        (TempId 2, call "makeChild" [], branch elseOuter (TempId 2))
  in
  let body =
    LoweringCode.let_
      ( child,
        call "makeChild" [],
        LoweringCode.branch (Var condition, branch thenOuter child, other) )
  in
  ( transform
      (aggregateContext "wrapChild" [ AST.TBool ] outerType)
      (functionWith "wrapChild" [ param condition AST.TBool ] outerType body),
    child )

let testReturnedAggregateTransfersOwnedValueAcrossBranches () =
  let body, child = branchTransfer true in
  let* () =
    require
      (not (hasRefCountIncForTemp child body))
      "Every returning branch should adopt the owned value without retaining it"
  in
  require
    (not (hasRefCountDecForTemp child body))
    "Branch-complete aggregate transfer should remove the original owner's \
     release"

let testOnlyTransferringBranchAdoptsOwnedValue () =
  let body, child = branchTransfer false in
  let packagesChild (operations, _) =
    List.exists
      (function _, TupleAlloc [ Var id ] -> id = child | _ -> false)
      operations
  in
  let transferring, abandoning =
    List.partition packagesChild (SSAOwnershipTestHelpers.returningPaths body)
  in
  let releasesChild operations =
    List.exists
      (function _, RefCountDec (Var id, _, _, _) -> id = child | _ -> false)
      operations
  in
  match (transferring, abandoning) with
  | [ (transferred, _) ], [ (abandoned, _) ] ->
      require
        ((not (hasRefCountIncForTemp child body))
        && (not (releasesChild transferred))
        && releasesChild abandoned)
        "The packaging path should transfer the child, and the other path \
         should release it"
  | _ -> Error "Expected one path to package the child and one to abandon it"

let testReturnedAggregateBalancesNestedOwnedAliases () =
  let innerType = AST.TTuple [ childType ] in
  let outerType = AST.TTuple [ innerType ] in
  let child = TempId 0
  and childAlias = TempId 1
  and inner = TempId 2
  and innerAlias = TempId 3
  and outer = TempId 4 in
  let body =
    LoweringCode.let_
      ( child,
        call "makeChild" [],
        LoweringCode.let_
          ( childAlias,
            Atom (Var child),
            LoweringCode.let_
              ( inner,
                TupleAlloc [ Var childAlias ],
                LoweringCode.let_
                  ( innerAlias,
                    Atom (Var inner),
                    LoweringCode.let_
                      ( outer,
                        TupleAlloc [ Var innerAlias ],
                        LoweringCode.return (Var outer) ) ) ) ) )
  in
  let body =
    transform
      (aggregateContext "wrapChild" [] outerType)
      (functionWith "wrapChild" [] outerType body)
  in
  let balanced root alias (operations, _) =
    let ownership =
      List.filter_map
        (function
          | _, RefCountInc (Var id, _, _, _) when id = root || id = alias ->
              Some `Retain
          | _, RefCountDec (Var id, _, _, _) when id = root || id = alias ->
              Some `Release
          | _ -> None)
        operations
    in
    ownership = [] || ownership = [ `Retain; `Release ]
  in
  require
    (List.for_all
       (fun path ->
         balanced child childAlias path && balanced inner innerAlias path)
       (SSAOwnershipTestHelpers.returningPaths body))
    ("Each nested field must take one owned edge through its alias\n"
    ^ SSAPrinter.formatSSAFunctions FunctionIdMap.empty [ body ])

let testReturnedAggregateDoesNotTransferDuplicatedAliases () =
  let outerType = AST.TTuple [ childType; childType ] in
  let child = TempId 0
  and first = TempId 1
  and second = TempId 2
  and outer = TempId 3 in
  let body =
    LoweringCode.let_
      ( child,
        call "makeChild" [],
        LoweringCode.let_
          ( first,
            Atom (Var child),
            LoweringCode.let_
              ( second,
                TypedAtom (Var child, childType),
                LoweringCode.let_
                  ( outer,
                    TupleAlloc [ Var first; Var second ],
                    LoweringCode.return (Var outer) ) ) ) )
  in
  let body =
    transform
      (aggregateContext "duplicateChild" [] outerType)
      (functionWith "duplicateChild" [] outerType body)
  in
  let retainCount =
    countRefCountIncsForTemps (TS.of_list [ first; second ]) body
  in
  require
    (retainCount = 1 && not (hasRefCountDecForTemp child body))
    (Printf.sprintf
       "Duplicated aliases should transfer one owned edge and retain one \
        shared edge; got %d retains"
       retainCount)

let testStaticStringBindingSkipsNoOpRcTraffic () =
  let string = TempId 0 and result = TempId 1 in
  let body =
    LoweringCode.let_
      ( string,
        Atom (StringLiteral "static"),
        LoweringCode.let_
          (result, Atom (int 1L), LoweringCode.return (Var result)) )
  in
  require
    (not
       (hasStringReleaseForTemp string
          (transform
             (context FunctionIdMap.empty)
             (functionWith "staticString" [] AST.TInt64 body))))
    "Static string binding should not emit a runtime no-op release"

let testKnownEmptyListBindingSkipsNoOpRcTraffic () =
  let list = TempId 0 and result = TempId 1 in
  let body =
    LoweringCode.let_
      ( list,
        TypedAtom (int 0L, AST.TList AST.TInt64),
        LoweringCode.let_
          (result, Atom (int 1L), LoweringCode.return (Var result)) )
  in
  require
    (not
       (hasRefCountDecForTemp list
          (transform
             (context FunctionIdMap.empty)
             (functionWith "emptyList" [] AST.TInt64 body))))
    "Known empty-list binding should not emit a runtime no-op release"

let testAggregateSkipsRetainsForKnownNonRcSentinels () =
  let listType = AST.TList AST.TInt64 in
  let resultType = AST.TTuple [ AST.TString; listType ] in
  let string = TempId 0 and list = TempId 1 and result = TempId 2 in
  let body =
    LoweringCode.let_
      ( string,
        Atom (StringLiteral "static"),
        LoweringCode.let_
          ( list,
            TypedAtom (int 0L, listType),
            LoweringCode.let_
              ( result,
                TupleAlloc [ Var string; Var list ],
                LoweringCode.return (Var result) ) ) )
  in
  let body =
    transform
      (context FunctionIdMap.empty)
      (functionWith "sentinelTuple" [] resultType body)
  in
  let* () =
    require
      (not (hasStringRetainForTemp string body))
      "Aggregate should not retain a known static string field"
  in
  require
    (not (hasRefCountIncForTemp list body))
    "Aggregate should not retain a known empty-list field"

let testNonSelfTailCallDoesNotLeaveDecAfterTailCall () =
  let p = TempId 0 and tuple = TempId 1 and result = TempId 2 in
  let body =
    LoweringCode.let_
      ( tuple,
        TupleAlloc [ Var p; int 1L ],
        LoweringCode.let_
          ( result,
            Call (TestIds.functionIdForName "callee", [ Var p ]),
            LoweringCode.return (Var result) ) )
  in
  let ctx =
    context
      (functionRegistry
         [
           ("callee", AST.TFunction ([ AST.TInt64 ], AST.TInt64));
           ("caller", AST.TFunction ([ AST.TInt64 ], AST.TInt64));
         ])
  in
  let func = functionWith "caller" [ param p AST.TInt64 ] AST.TInt64 body in
  let lowered =
    SSATailCallDetection.detect FunctionIdMap.empty (transform ctx func)
  in
  require
    (not (hasDecAfterNonSelfTailCall func.LoweringCode.id lowered))
    "Found RefCountDec after non-self TailCall; dec should execute before \
     tailcall"

let testAliasReturnMaterializesOwnershipEvenIfFunctionMarkedBorrowed () =
  let nodeType = AST.TList AST.TInt64 in
  let node = TempId 0 and index = TempId 1 and child = TempId 2 in
  let body =
    LoweringCode.let_
      ( child,
        RawGet (Var node, int 0L, Some nodeType),
        LoweringCode.return (Var child) )
  in
  let func =
    {
      (functionWith "Darklang.Stdlib.List.__node2GetChild_i64"
         [ param node nodeType; param index AST.TInt64 ]
         nodeType body)
      with
      LoweringCode.returnOwnership = BorrowedReturn;
    }
  in
  require
    (hasRefCountIncForTemp child (transform (context FunctionIdMap.empty) func))
    "Alias return should materialize ownership with RefCountInc even when \
     function is marked BorrowedReturn"

let elaborateSingleFieldRecordReuseWithTypes additionalTypes typeName fieldName
    fieldType =
  let descriptor : ANF.recordDescriptor =
    {
      ANF.sourceTypeName = typeName;
      runtimeTypeName = typeName;
      typeArgs = [];
      fields = [ (fieldName, fieldType); ("count", AST.TInt64) ];
      valueType = AST.TRecord (typeName, []);
    }
  in
  let recordType = AST.TRecord (descriptor.ANF.runtimeTypeName, []) in
  let makeOldName = "makeOld" ^ typeName and fixtureName = "reuse" ^ typeName in
  let replacement = TempId 0
  and old = TempId 1
  and source = TempId 2
  and result = TempId 3 in
  let info : TypeRegistries.recordTypeInfo =
    { TypeRegistries.typeParams = []; fields = descriptor.ANF.fields }
  in
  let ctx =
    {
      (context
         (functionRegistry
            [
              (makeOldName, AST.TFunction ([], fieldType));
              (fixtureName, AST.TFunction ([ fieldType ], recordType));
            ]))
      with
      RcTypeFacts.typeReg = M.of_list ((typeName, info) :: additionalTypes);
      recordFields =
        TypeRegistries.recordFieldsRegistry
          (M.of_list ((typeName, info) :: additionalTypes));
      recordParams =
        TypeRegistries.recordTypeParamsRegistry
          (M.of_list ((typeName, info) :: additionalTypes));
    }
  in
  let body =
    LoweringCode.let_
      ( old,
        call makeOldName [],
        LoweringCode.let_
          ( source,
            RecordAlloc (descriptor, [ Var old; int 1L ]),
            LoweringCode.let_
              ( result,
                RecordReuse
                  ( descriptor,
                    descriptor,
                    Var source,
                    [ Var replacement; int 2L ] ),
                LoweringCode.return (Var result) ) ) )
  in
  ( transform ctx
      (functionWith fixtureName [ param replacement fieldType ] recordType body),
    replacement,
    source )

let elaborateSingleFieldRecordReuse typeName fieldName fieldType =
  elaborateSingleFieldRecordReuseWithTypes [] typeName fieldName fieldType

let hasOrderedReset retain release index target replacement source func =
  let rec loop retained released = function
    | (_, value) :: rest when retain replacement value ->
        loop true released rest
    | (field, RecordGet (_, Var id, i)) :: (_, value) :: rest
      when retained && id = source && i = index && release field value ->
        loop retained true rest
    | (_, RecordReuse (_, descriptor, Var id, _)) :: _
      when id = source && target descriptor ->
        retained && released
    | _ :: rest -> loop retained released rest
    | [] -> false
  in
  List.exists
    (fun (operations, _) -> loop false false operations)
    (SSAOwnershipTestHelpers.returningPaths func)

let retainString id = function
  | RefCountIncString (Var other) when id = other -> true
  | _ -> false

let releaseString id = function
  | RefCountDecString (Var other) when id = other -> true
  | _ -> false

let retainGeneric id = function
  | RefCountInc (Var other, _, _, _) when id = other -> true
  | _ -> false

let releaseGeneric typ recursive id = function
  | RefCountDec (Var other, _, _, Some metadata)
    when id = other && metadata.MemoryModel.sourceType = Some typ -> (
      match (metadata.MemoryModel.releasePlan, recursive) with
      | Some _, None -> true
      | Some plan, Some required ->
          MemoryPlanning.SemanticTypeSet.mem required
            (MemoryPlanning.recursiveReleaseTypes plan)
      | _ -> false)
  | _ -> false

let bodyDiagnostic prefix body =
  prefix ^ SSAPrinter.formatSSAFunctions FunctionIdMap.empty [ body ]

let testRecordReuseRetainsReplacementBeforeReleasingOldChild () =
  let body, replacement, source =
    elaborateSingleFieldRecordReuse "ManagedReuseRecord" "label" AST.TString
  in
  if
    hasOrderedReset retainString releaseString 0
      (fun _ -> true)
      replacement source body
  then Ok ()
  else
    Error
      (bodyDiagnostic
         "Expected retain, displaced-child release, then record reuse; got "
         body)

let testCompositeRecordReuseCarriesRecursiveReleasePlan () =
  let listType = AST.TList AST.TInt64 in
  let body, replacement, source =
    elaborateSingleFieldRecordReuse "CompositeReuseRecord" "items" listType
  in
  if
    hasOrderedReset retainGeneric
      (releaseGeneric listType None)
      0
      (fun _ -> true)
      replacement source body
  then Ok ()
  else
    Error
      (bodyDiagnostic
         "Expected composite reuse to carry ordered recursive cleanup; got "
         body)

let testNestedRecordReuseCarriesRecursiveReleasePlan () =
  let name = "NestedReuseInner" in
  let typ = AST.TRecord (name, []) in
  let info : TypeRegistries.recordTypeInfo =
    {
      TypeRegistries.typeParams = [];
      fields = [ ("items", AST.TList AST.TInt64) ];
    }
  in
  let body, replacement, source =
    elaborateSingleFieldRecordReuseWithTypes
      [ (name, info) ]
      "NestedReuseOuter" "inner" typ
  in
  if
    hasOrderedReset retainGeneric (releaseGeneric typ None) 0
      (fun _ -> true)
      replacement source body
  then Ok ()
  else
    Error
      (bodyDiagnostic
         "Expected nested record reuse to carry ordered recursive cleanup; got "
         body)

let testRecursiveRecordReuseCarriesTypedBackEdgeReleasePlan () =
  let name = "RecursiveReuseNode" in
  let typ = AST.TRecord (name, []) in
  let children = AST.TList typ in
  let info : TypeRegistries.recordTypeInfo =
    {
      TypeRegistries.typeParams = [];
      fields = [ ("value", AST.TInt64); ("children", children) ];
    }
  in
  let body, replacement, source =
    elaborateSingleFieldRecordReuseWithTypes
      [ (name, info) ]
      "RecursiveReuseContainer" "children" children
  in
  if
    hasOrderedReset retainGeneric
      (releaseGeneric children (Some typ))
      0
      (fun _ -> true)
      replacement source body
  then Ok ()
  else
    Error
      (bodyDiagnostic
         "Expected recursive record reuse to carry a typed back-edge cleanup; \
          got "
         body)

let sumReuse recursive =
  let name = if recursive then "RecursiveReuseChain" else "ReuseChoice" in
  let sumType = AST.TSum (name, []) in
  let oldPayloadType =
    if recursive then AST.TList sumType else AST.TList AST.TInt64
  in
  let newPayloadType = if recursive then oldPayloadType else AST.TString in
  let descriptor : ANF.recordDescriptor =
    {
      ANF.sourceTypeName = name;
      runtimeTypeName = name;
      typeArgs = [];
      fields = [ ("$tag", AST.TInt64); ("$payload", oldPayloadType) ];
      valueType = sumType;
    }
  in
  let target =
    {
      descriptor with
      ANF.fields = [ ("$tag", AST.TInt64); ("$payload", newPayloadType) ];
    }
  in
  let makeOldName =
    if recursive then "makeOldRecursiveReuseChain" else "makeOldReuseChoice"
  in
  let fixtureName =
    if recursive then "reuseRecursiveReuseChain" else "reuseChoice"
  in
  let replacement = TempId 0
  and old = TempId 1
  and source = TempId 2
  and result = TempId 3 in
  let shape : MemoryModel.rcSumShapeInfo =
    {
      MemoryModel.typeParams = [];
      payloads =
        (if recursive then [ (0, Some oldPayloadType) ]
         else [ (0, Some oldPayloadType); (1, Some newPayloadType) ]);
      unaryPayloadTags =
        (if recursive then MemoryModel.IntSet.empty
         else MemoryModel.IntSet.of_list [ 0; 1 ]);
    }
  in
  let ctx =
    {
      (context
         (functionRegistry
            [
              (makeOldName, AST.TFunction ([], oldPayloadType));
              (fixtureName, AST.TFunction ([ newPayloadType ], sumType));
            ]))
      with
      RcTypeFacts.sumShapeReg = M.singleton name shape;
    }
  in
  let body =
    LoweringCode.let_
      ( old,
        call makeOldName [],
        LoweringCode.let_
          ( source,
            RecordAlloc (descriptor, [ int 0L; Var old ]),
            LoweringCode.let_
              ( result,
                RecordReuse
                  ( descriptor,
                    target,
                    Var source,
                    [ int (if recursive then 0L else 1L); Var replacement ] ),
                LoweringCode.return (Var result) ) ) )
  in
  ( transform ctx
      (functionWith fixtureName
         [ param replacement newPayloadType ]
         sumType body),
    replacement,
    source,
    target,
    oldPayloadType,
    sumType )

let testBoxedSumReuseReleasesSourceVariantBeforeOverwrite () =
  let body, replacement, source, target, oldPayloadType, _ = sumReuse false in
  if
    hasOrderedReset retainString
      (releaseGeneric oldPayloadType None)
      1 (( = ) target) replacement source body
  then Ok ()
  else
    Error
      (bodyDiagnostic
         "Expected boxed-sum payload release before variant overwrite; got "
         body)

let testRecursiveBoxedSumReuseCarriesTypedBackEdgeReleasePlan () =
  let body, replacement, source, _, payloadType, sumType = sumReuse true in
  if
    hasOrderedReset retainGeneric
      (releaseGeneric payloadType (Some sumType))
      1
      (fun _ -> true)
      replacement source body
  then Ok ()
  else
    Error
      (bodyDiagnostic
         "Expected recursive boxed-sum reuse to carry typed back-edge cleanup; \
          got "
         body)
