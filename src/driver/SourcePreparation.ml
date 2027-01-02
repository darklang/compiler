(* SourcePreparation.ml - Prepare checked declarations through specialization and closure lowering. *)
[@@@warning "-4"]

module C = CheckedAST
module X = CompilationContexts
module M = StringOrder.Map
module S = StringOrder.Set
module F = SpecializationIdentity.FunctionSet
module K = SpecializationIdentity.SpecSet
module B = C.BindingIdMap
module BS = ClosureAnalysis.BindingSet

let ( let* ) = Result.bind

(*
   Helper functions for exception-to-Result conversion (Darklang compatibility)
   Extract return types from a FuncReg (FunctionRegistry maps func name -> full type)
   This is needed because buildReturnTypeReg only includes functions in the current program,
   but we need return types for all callable functions (including stdlib)
*)
let extractReturnTypes funcReg =
  FunctionIdMap.toList funcReg
  |> List.map (fun (id, (name, typ)) ->
      match typ with
      | AST.TFunction (_, returnType) -> (id, (name, returnType))
      | other ->
          Crash.crash
            ("extractReturnTypes: Non-function type '"
            ^ StructuralFormat.semanticType other
            ^ "' found in FuncReg for '" ^ name ^ "'"))
  |> FunctionIdMap.ofList

let emptyRegistries moduleRegistry =
  {
    AST_to_SSA.scopeContracts = FunctionIdMap.empty;
    inertFunctionScopes = F.empty;
    typeReg = M.empty;
    typeNames = TypeRegistries.emptyTypeNames;
    releaseTypes = MemoryPlanning.emptyReleaseTypes;
    recordTypeParamsReg = M.empty;
    variantLookup = M.empty;
    sumMetadata = { LoweringPrimitives.names = S.empty; cases = M.empty };
    funcReg = FunctionIdMap.empty;
    functionIds = M.empty;
    functionNames = FunctionIdMap.empty;
    funcParams = M.empty;
    moduleRegistry;
    recursiveMembers = FunctionIdMap.empty;
  }

let measure recorder name operation =
  let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
  let result = operation () in
  PipelineDiagnostics.recordPassTiming recorder name
    ((Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start);
  result

let liftLambdasWithBase baseTypeReg baseVariantLookup baseFunctions recorder
    program =
  measure recorder "AST -> SSA Preparation: Lambda Lifting" (fun () ->
      LiftFunctions.liftLambdasInProgram baseTypeReg baseVariantLookup
        baseFunctions program)

let mergeSpecRegistries base overlay =
  SpecializationIdentity.SpecMap.fold SpecializationIdentity.SpecMap.add overlay
    base

let collectLocalSpecs genericDefs program =
  Monomorphization.collectProgramSpecs program
  |> K.filter (fun (name, _) -> M.mem name genericDefs)

type monomorphizationMode =
  | Monomorphize of SpecializationIdentity.genericFuncDefs option
  | ReplaceTypeApps of SpecializationIdentity.specRegistry

(* A specialization can introduce references or definitions, so inspect
   the program at each boundary with the same lexical binding rules. *)
let valueReferences topLevels =
  List.fold_left
    (fun (defined, used) -> function
      | C.FunctionDef func ->
          let parameters =
            NonEmptyList.toList func.C.params |> List.map fst |> BS.of_list
          in
          ( defined,
            BS.union used (ClosureAnalysis.freeVars func.C.body parameters) )
      | C.ValueDef value ->
          ( BS.add value.C.id defined,
            BS.union used (ClosureAnalysis.freeVars value.C.body BS.empty) )
      | C.Expression expression ->
          (defined, BS.union used (ClosureAnalysis.freeVars expression BS.empty))
      | C.TypeDef _ -> (defined, used))
    (BS.empty, BS.empty) topLevels

(* A top-level binding carries the canonical key of its checked artifact.
   Locals with the same display name cannot refer to that artifact. *)
let inheritedName defined id =
  if BS.mem id defined then None else AST.topLevelValueName id

let requiredValues seed inheritedValues topLevels =
  if M.is_empty inheritedValues then []
  else
    let defined, direct = valueReferences topLevels in
    let rec reachable pending needed =
      match BS.min_elt_opt pending with
      | None -> M.bindings needed
      | Some id -> (
          let pending = BS.remove id pending in
          match inheritedName defined id with
          | Some name when not (M.mem name needed) -> (
              match M.find_opt name inheritedValues with
              | Some (artifact : X.checkedValueArtifact) ->
                  reachable
                    (BS.union pending
                       (ClosureAnalysis.freeVars artifact.X.body BS.empty))
                    (M.add name artifact needed)
              | None -> reachable pending needed)
          | Some _ | None -> reachable pending needed)
    in
    (* Traverse dependencies by ID but emit them in canonical name order. *)
    reachable (BS.union seed direct) M.empty

(* Import inherited checked values before specialization so their bodies cross
   every preparation boundary together with local declarations. *)
let importInheritedValuesWith seed recorder inheritedValues program =
  let symbols, topLevels = C.viewProgram program in
  let inheritedEntries = requiredValues seed inheritedValues topLevels in
  let inherited, symbols, compositionTicks, definitionTicks =
    List.fold_left
      (fun (collected, symbols, compositionTicks, definitionTicks)
           (name, (artifact : X.checkedValueArtifact)) ->
        let compositionStart =
          if Option.is_some recorder then Mtime_clock.elapsed_ns () else 0L
        in
        (* Checked value bodies carry canonical IDs. Their reusable
           artifacts retain only the cursor needed for later fresh binders. *)
        let symbols = C.includeBindingCursor artifact.X.bindingCursor symbols in
        let compositionTicks =
          if Option.is_some recorder then
            Int64.add compositionTicks
              (Int64.sub (Mtime_clock.elapsed_ns ()) compositionStart)
          else compositionTicks
        in
        let definitionStart =
          if Option.is_some recorder then Mtime_clock.elapsed_ns () else 0L
        in
        let id, symbols = C.internValue name symbols in
        let definition =
          C.ValueDef
            {
              C.id;
              name;
              typ = C.checkedType artifact.X.typ;
              body = artifact.X.body;
            }
        in
        let definitionTicks =
          if Option.is_some recorder then
            Int64.add definitionTicks
              (Int64.sub (Mtime_clock.elapsed_ns ()) definitionStart)
          else definitionTicks
        in
        (definition :: collected, symbols, compositionTicks, definitionTicks))
      ([], symbols, 0L, 0L) inheritedEntries
  in
  let milliseconds ticks = Int64.to_float ticks *. 1000. /. 1000000000. in
  PipelineDiagnostics.recordPassTiming recorder
    "AST -> SSA Value Import: Binding Cursor Composition"
    (milliseconds compositionTicks);
  PipelineDiagnostics.recordPassTiming recorder
    "AST -> SSA Value Import: Definition Construction"
    (milliseconds definitionTicks);
  match inherited with
  | [] -> program
  | _ -> C.programFromCheckedParts (symbols, List.rev_append inherited topLevels)

let importInheritedValues = importInheritedValuesWith BS.empty

let rec mapCalls rewrite expr =
  let recurse = mapCalls rewrite in
  let args = NonEmptyList.map recurse in
  match expr with
  | C.Call (target, values) -> rewrite target (args values)
  | C.Let (pattern, value, body) -> C.Let (pattern, recurse value, recurse body)
  | C.RecursiveLet (recursion, value, body) ->
      C.RecursiveLet (recursion, recurse value, recurse body)
  | C.Lambda (parameters, annotation, body) ->
      C.Lambda (parameters, annotation, recurse body)
  | C.Match (value, cases) ->
      C.Match
        ( recurse value,
          NonEmptyList.map
            (fun (case : C.matchCase) ->
              {
                case with
                C.guard = Option.map recurse case.C.guard;
                body = recurse case.C.body;
              })
            cases )
  | C.BoundaryRender (renderer, value) ->
      C.BoundaryRender (renderer, recurse value)
  | C.BinOp (operation, left, right) ->
      C.BinOp (operation, recurse left, recurse right)
  | C.ReturnScope (target, typ, value) ->
      C.ReturnScope (target, typ, recurse value)
  | C.EarlyReturn (target, value) -> C.EarlyReturn (target, recurse value)
  | C.UnaryOp (operation, value) -> C.UnaryOp (operation, recurse value)
  | C.If (condition, yes, no) ->
      C.If (recurse condition, recurse yes, recurse no)
  | C.Sequence (first, next) -> C.Sequence (recurse first, recurse next)
  | C.TypeApp (target, parameters, values) ->
      C.TypeApp (target, parameters, args values)
  | C.TupleLiteral elements ->
      C.TupleLiteral (C.mapTupleElements recurse elements)
  | C.TupleAccess (value, index) -> C.TupleAccess (recurse value, index)
  | C.DictLiteral (key, value, entries) ->
      C.DictLiteral
        ( key,
          value,
          List.map (fun (key, value) -> (recurse key, recurse value)) entries )
  | C.RecordLiteral (reference, fields) ->
      C.RecordLiteral (reference, C.mapRecordFields recurse fields)
  | C.RecordUpdate (record, fields) ->
      C.RecordUpdate
        ( recurse record,
          List.map (fun (name, value) -> (name, recurse value)) fields )
  | C.RecordAccess (record, field) -> C.RecordAccess (recurse record, field)
  | C.Constructor (reference, fields) ->
      C.Constructor (reference, List.map recurse fields)
  | C.ListLiteral values -> C.ListLiteral (List.map recurse values)
  | C.Apply (target, values) -> C.Apply (recurse target, args values)
  | C.IndirectApply (target, values) ->
      C.IndirectApply (recurse target, args values)
  | C.Closure (target, captures) -> C.Closure (target, List.map recurse captures)
  | C.InterpolatedString parts ->
      C.InterpolatedString
        (List.map
           (function
             | C.StringText _ as part -> part
             | C.StringExpr value -> C.StringExpr (recurse value))
           parts)
  | C.PendingIntegerLiteral _ | C.UnitLiteral | C.Int64Literal _
  | C.Int128Literal _ | C.BigIntLiteral _ | C.Int8Literal _ | C.Int16Literal _
  | C.Int32Literal _ | C.UInt8Literal _ | C.UInt16Literal _ | C.UInt32Literal _
  | C.UInt64Literal _ | C.UInt128Literal _ | C.BoolLiteral _ | C.StringLiteral _
  | C.BlobLiteral _ | C.CharLiteral _ | C.FloatLiteral _ | C.RuntimeError _
  | C.Local _ | C.FuncRef _ | C.GenericFuncRef _ ->
      expr

let rec calledFunctions expr found =
  let all values found =
    List.fold_left (Fun.flip calledFunctions) found values
  in
  let args values = all (NonEmptyList.toList values) in
  match expr with
  | C.Call (target, values) -> args values (target :: found)
  | C.Let (_, value, body)
  | C.RecursiveLet (_, value, body)
  | C.BinOp (_, value, body)
  | C.Sequence (value, body) ->
      all [ value; body ] found
  | C.Lambda (_, _, value)
  | C.BoundaryRender (_, value)
  | C.ReturnScope (_, _, value)
  | C.EarlyReturn (_, value)
  | C.UnaryOp (_, value)
  | C.TupleAccess (value, _)
  | C.RecordAccess (value, _) ->
      calledFunctions value found
  | C.Match (value, cases) ->
      NonEmptyList.toList cases
      |> List.fold_left
           (fun found (case : C.matchCase) ->
             all (Option.to_list case.C.guard @ [ case.C.body ]) found)
           (calledFunctions value found)
  | C.If (condition, yes, no) -> all [ condition; yes; no ] found
  | C.TypeApp (_, _, values) -> args values found
  | C.TupleLiteral elements -> all (C.tupleElementsToList elements) found
  | C.DictLiteral (_, _, entries) ->
      all (List.concat_map (fun (key, value) -> [ key; value ]) entries) found
  | C.RecordLiteral (_, fields) ->
      all (List.map snd (C.recordFieldsInSourceOrder fields)) found
  | C.RecordUpdate (record, fields) -> all (record :: List.map snd fields) found
  | C.Constructor (_, values) | C.ListLiteral values | C.Closure (_, values) ->
      all values found
  | C.Apply (target, values) | C.IndirectApply (target, values) ->
      all (target :: NonEmptyList.toList values) found
  | C.InterpolatedString parts ->
      all
        (List.filter_map
           (function
             | C.StringText _ -> None | C.StringExpr value -> Some value)
           parts)
        found
  | C.PendingIntegerLiteral _ | C.UnitLiteral | C.Int64Literal _
  | C.Int128Literal _ | C.BigIntLiteral _ | C.Int8Literal _ | C.Int16Literal _
  | C.Int32Literal _ | C.UInt8Literal _ | C.UInt16Literal _ | C.UInt32Literal _
  | C.UInt64Literal _ | C.UInt128Literal _ | C.BoolLiteral _ | C.StringLiteral _
  | C.BlobLiteral _ | C.CharLiteral _ | C.FloatLiteral _ | C.RuntimeError _
  | C.Local _ | C.FuncRef _ | C.GenericFuncRef _ ->
      found

(* Materialize checked module values as one lexical binding per execution
   scope. This gives every reference ordinary value semantics through the
   existing ANF ownership pipeline and leaves no value-only lowering cases.
   A function whose calls reach computed values gets a twin taking those
   values as trailing parameters; its direct calls pass them along, so an
   entry computes each value once instead of once per call. *)
let materializeProgramValues program =
  let symbols, topLevels = C.viewProgram program in
  let currentValues =
    List.filter_map
      (function
        | C.ValueDef value ->
            Some (value.C.name, (value.C.id, value.C.typ, value.C.body))
        | _ -> None)
      topLevels
  in
  let rawBindings =
    List.map (fun (name, (id, _, body)) -> (name, id, body)) currentValues
  in
  (* Checked top-level value references already carry canonical BindingIds.
    The old name-based repair walked every body again, including programs
    with no references requiring repair. *)
  let bindings = rawBindings in
  let valueIds = List.map (fun (_, id, _) -> id) bindings |> BS.of_list in
  let dependencies =
    List.map
      (fun (_, id, body) ->
        (id, BS.inter valueIds (ClosureAnalysis.freeVars body BS.empty)))
      bindings
    |> List.to_seq |> B.of_seq
  in
  (* Outlining a literal replaces one cheap instruction with a call and can
    regress runtime code. Share bodies that have actual lowering work. *)
  let cheapValueIds =
    List.filter_map
      (fun (_, id, body) ->
        match body with
        | C.PendingIntegerLiteral _ | C.UnitLiteral | C.Int64Literal _
        | C.Int128Literal _ | C.Int8Literal _ | C.Int16Literal _
        | C.Int32Literal _ | C.UInt8Literal _ | C.UInt16Literal _
        | C.UInt32Literal _ | C.UInt64Literal _ | C.UInt128Literal _
        | C.BigIntLiteral _ | C.BoolLiteral _ | C.StringLiteral _
        | C.BlobLiteral _ | C.CharLiteral _ | C.FloatLiteral _ | C.Local _
        | C.ListLiteral []
        | C.DictLiteral (_, _, [])
        | C.Constructor (_, []) ->
            Some id
        | _ -> None)
      bindings
    |> BS.of_list
  in
  let valueTypes =
    List.map (fun (_, (id, typ, _)) -> (id, typ)) currentValues
    |> List.to_seq |> B.of_seq
  in
  let helperName name = "__dark_value_materializer_" ^ name in
  let symbols =
    List.fold_left
      (fun symbols (name, (id, _, _)) ->
        if not (BS.mem id cheapValueIds) then
          snd (C.internFunction (helperName name) symbols)
        else symbols)
      symbols currentValues
  in
  let helperIds =
    List.filter_map
      (fun (name, id, _) ->
        Option.map
          (fun functionId -> (id, functionId))
          (C.tryFindFunctionId (helperName name) symbols))
      bindings
    |> List.to_seq |> B.of_seq
  in
  let bindingOrder =
    List.mapi (fun index (_, id, _) -> (id, index)) bindings
    |> List.to_seq |> B.of_seq
  in
  let dependencyArgs =
    B.map
      (fun required ->
        BS.elements required
        |> List.stable_sort (fun a b ->
            let ordinal id =
              match B.find_opt id bindingOrder with
              | Some index -> index
              | None -> Crash.crash "Missing checked value dependency"
            in
            Int.compare (ordinal a) (ordinal b)))
      dependencies
  in
  let wrap excluded body =
    let direct =
      BS.diff
        (BS.inter valueIds (ClosureAnalysis.freeVars body BS.empty))
        excluded
    in
    if BS.is_empty direct then (BS.empty, body)
    else
      let rec required pending needed =
        match pending with
        | [] -> needed
        | id :: rest when BS.mem id needed -> required rest needed
        | id :: rest ->
            let next =
              Option.value ~default:BS.empty (B.find_opt id dependencies)
              |> fun values -> BS.diff values excluded |> BS.elements
            in
            required (next @ rest) (BS.add id needed)
      in
      let needed = required (BS.elements direct) BS.empty in
      let selected =
        List.filter (fun (_, id, _) -> BS.mem id needed) bindings
      in
      let rec orderByDependencies ordered = function
        | [] -> ordered
        | remaining -> (
            let remainingNames =
              List.map (fun (_, id, _) -> id) remaining |> BS.of_list
            in
            let ready =
              List.filter
                (fun (_, id, _) ->
                  BS.is_empty
                    (BS.inter
                       (BS.remove id remainingNames)
                       (Option.value ~default:BS.empty
                          (B.find_opt id dependencies))))
                remaining
            in
            match ready with
            | [] ->
                Crash.crash
                  "Checked top-level values contain a cyclic materialization \
                   dependency"
            | _ ->
                let readyNames =
                  List.map (fun (_, id, _) -> id) ready |> BS.of_list
                in
                let pending =
                  List.filter
                    (fun (_, id, _) -> not (BS.mem id readyNames))
                    remaining
                in
                orderByDependencies (ordered @ ready) pending)
      in
      let ordered = orderByDependencies [] selected in
      let materialized =
        List.fold_right
          (fun (_, id, value) result ->
            let initialValue =
              if BS.mem id cheapValueIds then value
              else
                let arguments =
                  Option.value ~default:[] (B.find_opt id dependencyArgs)
                  |> List.map (fun id -> C.Local id)
                in
                let arguments =
                  match arguments with
                  | [] -> NonEmptyList.singleton C.UnitLiteral
                  | _ -> NonEmptyList.fromList arguments
                in
                let helperId =
                  match B.find_opt id helperIds with
                  | Some id -> id
                  | None -> Crash.crash "Missing checked value materializer"
                in
                C.Call (helperId, arguments)
            in
            C.Let (C.LPVariable id, initialValue, result))
          ordered body
      in
      (needed, materialized)
  in
  let parameterSet (definition : C.functionDef) =
    NonEmptyList.toList definition.C.params |> List.map fst |> BS.of_list
  in
  (* Computed values a body names, directly or through literal aliases. *)
  let computedUses excluded body =
    let rec expand pending found =
      match pending with
      | [] -> found
      | id :: rest when BS.mem id found || BS.mem id excluded ->
          expand rest found
      | id :: rest ->
          let next =
            if BS.mem id cheapValueIds then
              Option.value ~default:BS.empty (B.find_opt id dependencies)
              |> BS.elements
            else []
          in
          expand (next @ rest) (BS.add id found)
    in
    let direct = BS.inter valueIds (ClosureAnalysis.freeVars body BS.empty) in
    BS.diff (expand (BS.elements direct) BS.empty) cheapValueIds
  in
  let threadable =
    List.filter_map
      (function
        | C.FunctionDef definition when definition.C.typeParams = [] ->
            Some
              ( definition.C.id,
                ( computedUses (parameterSet definition) definition.C.body,
                  calledFunctions definition.C.body [] ) )
        | _ -> None)
      topLevels
    |> FunctionIdMap.ofList
  in
  let rec settle needs =
    let next =
      FunctionIdMap.map
        (fun id need ->
          let _, calls = FunctionIdMap.find id threadable in
          List.fold_left
            (fun need callee ->
              match FunctionIdMap.tryFind callee needs with
              | Some more -> BS.union need more
              | None -> need)
            need calls)
        needs
    in
    if
      FunctionIdMap.forall
        (fun id need -> BS.equal need (FunctionIdMap.find id needs))
        next
    then needs
    else settle next
  in
  let needs =
    settle (FunctionIdMap.map (fun _ (own, _) -> own) threadable)
    |> FunctionIdMap.filter (fun _ need -> not (BS.is_empty need))
  in
  let twinName name = "__dark_value_threaded_" ^ name in
  let symbols, twins =
    List.fold_left
      (fun (symbols, twins) -> function
        | C.FunctionDef definition -> (
            match FunctionIdMap.tryFind definition.C.id needs with
            | Some need ->
                let twinId, symbols =
                  C.internFunction (twinName definition.C.name) symbols
                in
                (symbols, FunctionIdMap.add definition.C.id (twinId, need) twins)
            | None -> (symbols, twins))
        | _ -> (symbols, twins))
      (symbols, FunctionIdMap.empty)
      topLevels
  in
  let valueLocals need = BS.elements need |> List.map (fun id -> C.Local id) in
  let callTwins target values =
    match FunctionIdMap.tryFind target twins with
    | Some (twinId, need) ->
        C.Call
          ( twinId,
            NonEmptyList.fromList (NonEmptyList.toList values @ valueLocals need)
          )
    | None -> C.Call (target, values)
  in
  let materialized, usedValues =
    List.fold_left
      (fun (items, used) item ->
        match item with
        | C.ValueDef _ -> (items, used)
        | C.FunctionDef definition -> (
            let parameters = parameterSet definition in
            match FunctionIdMap.tryFind definition.C.id twins with
            | Some (twinId, need) ->
                let twinParams =
                  NonEmptyList.toList definition.C.params
                  @ List.map
                      (fun id ->
                        match B.find_opt id valueTypes with
                        | Some typ -> (id, typ)
                        | None -> Crash.crash "Missing checked value type")
                      (BS.elements need)
                in
                let twinNeeded, twinBody =
                  wrap (BS.union parameters need)
                    (mapCalls callTwins definition.C.body)
                in
                let twin =
                  {
                    definition with
                    C.id = twinId;
                    name = twinName definition.C.name;
                    params = NonEmptyList.fromList twinParams;
                    body = twinBody;
                  }
                in
                let entry =
                  C.Call
                    ( twinId,
                      NonEmptyList.fromList
                        (List.map
                           (fun (id, _) -> C.Local id)
                           (NonEmptyList.toList definition.C.params)
                        @ valueLocals need) )
                in
                let needed, body = wrap parameters entry in
                ( C.FunctionDef twin
                  :: C.FunctionDef { definition with C.body; recursion = None }
                  :: items,
                  BS.union used (BS.union needed twinNeeded) )
            | None ->
                let needed, body = wrap parameters definition.C.body in
                ( C.FunctionDef { definition with C.body } :: items,
                  BS.union used needed ))
        | C.Expression expr ->
            let needed, body = wrap BS.empty expr in
            (C.Expression body :: items, BS.union used needed)
        | C.TypeDef _ -> (item :: items, used))
      ([], BS.empty) topLevels
  in
  (* A helper owns each checked value body once; scopes that are not given a
    value bind its result in dependency order. *)
  let helpers =
    List.filter_map
      (fun (name, (id, typ, body)) ->
        if (not (BS.mem id usedValues)) || BS.mem id cheapValueIds then None
        else
          let parameters =
            Option.value ~default:[] (B.find_opt id dependencyArgs)
            |> List.map (fun id ->
                let typ =
                  match B.find_opt id valueTypes with
                  | Some typ -> typ
                  | None -> Crash.crash "Missing checked value type"
                in
                (id, C.semanticType typ))
          in
          let parameters =
            match parameters with
            | [] ->
                NonEmptyList.singleton
                  (AST.topLevelValueId (name ^ "#unit"), AST.TUnit)
            | _ -> NonEmptyList.fromList parameters
          in
          let functionId =
            match B.find_opt id helperIds with
            | Some id -> id
            | None -> Crash.crash "Missing checked value materializer"
          in
          Some
            (C.FunctionDef
               {
                 C.id = functionId;
                 name = helperName name;
                 typeParams = [];
                 params = C.checkedParams parameters;
                 returnType = typ;
                 bodyType = typ;
                 body;
                 recursion = None;
               }))
      currentValues
  in
  (* Reuse the call list above to skip unrelated bodies during character
     specialization. Wrapping a source definition only adds calls to fresh
     materializers or twins. Always inspect generated bodies themselves. *)
  let mayCall id matches =
    match FunctionIdMap.tryFind id threadable with
    | Some (_, calls) -> List.exists matches calls
    | None -> true
  in
  (C.programFromCheckedParts (symbols, List.rev materialized @ helpers), mayCall)

(* Inherited values the program names but doesn't define. *)
let missingInheritedValues inheritedValues program =
  if M.is_empty inheritedValues then BS.empty
  else
    let defined, used = valueReferences (C.programTopLevels program) in
    BS.filter
      (fun id ->
        match inheritedName defined id with
        | Some name -> M.mem name inheritedValues
        | None -> false)
      used

let rec specializeProgram ?prepare ?(seed = BS.empty) ~available mode
    inheritedValues recorder original =
  let program =
    measure recorder "AST -> SSA Preparation: Value Import" (fun () ->
        importInheritedValuesWith seed recorder inheritedValues original)
  in
  (* Specializing a stdlib generic can bring in a body naming a value nothing
     imported yet (Dict.isEmpty's Dict.empty): import it and specialize again. *)
  let* specialized, specs =
    specializeOnce ?prepare ~available mode recorder program
  in
  let missing =
    BS.diff (missingInheritedValues inheritedValues specialized) seed
  in
  if BS.is_empty missing then Ok (specialized, specs)
  else
    specializeProgram ?prepare ~available ~seed:(BS.union seed missing) mode
      inheritedValues recorder original

and specializeOnce ?prepare ~available mode recorder program =
  measure recorder "AST -> SSA Preparation: Monomorphization" (fun () ->
      match mode with
      | Monomorphize None -> PrepareFunctions.monomorphize ?prepare program
      | Monomorphize (Some defs) ->
          PrepareFunctions.monomorphizeWithExternalDefs ?prepare ~available defs
            program
      | ReplaceTypeApps registry ->
          let* program =
            Monomorphization.replaceTypeAppsInProgramWithRegistry registry
              program
          in
          Ok (program, registry))

let prepareSpecializedProgramForSSA baseTypeReg baseVariantLookup baseFuncNames
    baseFunctions recorder monomorphized =
  let monomorphized, mayCall =
    measure recorder "AST -> SSA Preparation: Value Materialization" (fun () ->
        materializeProgramValues monomorphized)
  in
  let monomorphized =
    measure recorder "AST -> SSA Preparation: Indexed Bool lists" (fun () ->
        SpecializeBitmapWorkers.run monomorphized)
  in
  let monomorphized =
    (* Recognize byte ranges before fusing their reverse/fromList finish.
       Try contiguous runs before lowering remaining scans to grapheme cursors. *)
    measure recorder "AST -> SSA Preparation: ASCII range copy" (fun () ->
        AsciiRangeCopy.run monomorphized)
  in
  let monomorphized =
    measure recorder "AST -> SSA Preparation: Character lists" (fun () ->
        CharacterLists.run ~mayCall monomorphized)
  in
  let monomorphized =
    measure recorder "AST -> SSA Preparation: String walks" (fun () ->
        SpecializeStringWalks.run ~mayCall monomorphized)
  in
  let monomorphized =
    measure recorder "AST -> SSA Preparation: String scanners" (fun () ->
        SpecializeStringScanners.run ~calledFunctions ~mapCalls monomorphized)
  in
  let needsLowering =
    measure recorder "AST -> SSA Preparation: Lambda Analysis" (fun () ->
        let _, topLevels = C.viewProgram monomorphized in
        let localNames =
          List.filter_map
            (function C.FunctionDef f -> Some f.C.name | _ -> None)
            topLevels
          |> S.of_list
        in
        Monomorphization.programNeedsLambdaLowering
          (S.union baseFuncNames localNames)
          monomorphized)
  in
  if needsLowering then
    measure recorder "AST -> SSA Preparation: Lambda Lowering" (fun () ->
        let inlined =
          measure recorder "AST -> SSA Preparation: Lambda Inlining" (fun () ->
              InlineLambdas.inlineLambdasInProgram monomorphized)
        in
        liftLambdasWithBase baseTypeReg baseVariantLookup baseFunctions recorder
          inlined)
  else Ok monomorphized

let prepareProgramForSSA ?prepare ~available mode baseTypeReg baseVariantLookup
    baseFuncNames baseFunctions inheritedValues recorder program =
  let prepare =
    Option.map (fun rewrite -> Monomorphization.WholeProgram rewrite) prepare
  in
  let* monomorphized, _ =
    specializeProgram ?prepare ~available mode inheritedValues recorder program
  in
  prepareSpecializedProgramForSSA baseTypeReg baseVariantLookup baseFuncNames
    baseFunctions recorder monomorphized

(* Declaration compilation can create concrete diagnostic renderers before any entry
   expression is compiled. Close their generated collection dependencies here,
   before lambda lowering or reusable native code can preserve the placeholder. *)
let prepareDiagnosticRenderers libraryShapes env definitions isCompiled registry
    program =
  let rec materialize registry externalSpecs program =
    let symbols, tops =
      ValueRendering.rewriteDiagnosticRenderers libraryShapes env program
      |> C.viewProgram
    in
    let symbols, tops =
      CheckedMaterializeHelpers.materializeEqHelpersInTopLevelsWithIndexedSums
        ~isCompiled symbols env.Types.aliasReg env.Types.indexedTypeReg
        env.Types.variantLookup env.Types.indexedSumTypeReg tops
    in
    let tops =
      List.filter
        (function
          | C.FunctionDef func -> not (isCompiled func.C.name) | _ -> true)
        tops
    in
    let program = C.programFromCheckedParts (symbols, tops) in
    let requested =
      collectLocalSpecs definitions program
      |> K.filter (fun key ->
          not
            (SpecializationIdentity.SpecMap.mem key registry
            || K.mem key externalSpecs))
    in
    if K.is_empty requested then
      let replacements =
        Monomorphization.registryWithExternalSpecs registry externalSpecs
      in
      let* program =
        Monomorphization.replaceTypeAppsInProgramWithRegistry replacements
          program
      in
      Ok (program, registry)
    else
      let* specialization =
        Monomorphization.specializeFromSpecs ~available:registry symbols
          definitions requested
      in
      let symbols, functions =
        SpecializationIdentity.importSpecializedFunctions
          specialization.SpecializationIdentity.symbols
          specialization.SpecializationIdentity.specializedFuncs
      in
      let existing =
        List.filter_map
          (function C.FunctionDef func -> Some func.C.name | _ -> None)
          tops
        |> S.of_list
      in
      let newFunctions =
        List.filter_map
          (fun (func : C.functionDef) ->
            if isCompiled func.C.name || S.mem func.C.name existing then None
            else Some (C.FunctionDef func))
          functions
      in
      materialize specialization.SpecializationIdentity.specRegistry
        (K.union externalSpecs
           specialization.SpecializationIdentity.externalSpecs)
        (C.programFromCheckedParts (symbols, newFunctions @ tops))
  in
  materialize registry K.empty program

let buildRegistriesForProgram recorder baseSymbols symbols
    (baseRegistries : AST_to_SSA.registries) typeDefs functions =
  let moduleRegistry = baseRegistries.AST_to_SSA.moduleRegistry in
  let measure name operation =
    match recorder with
    | None -> operation ()
    | Some _ -> measure recorder name operation
  in
  let aliasReg, resolvedFunctions =
    measure "AST -> SSA Registry: Alias Resolution" (fun () ->
        let aliasReg = AST_to_SSA.buildAliasRegistry typeDefs in
        (aliasReg, AST_to_SSA.resolveAliasesInFunctions aliasReg functions))
  in
  let phaseRecorder =
    Option.map
      (fun recorder ->
        fun name elapsed ->
         recorder
           {
             CompilerOptions.pass = name;
             elapsed = Int64.of_float (elapsed *. 1e6);
           })
      recorder
  in
  let construct = measure "AST -> SSA Registry: Local Construction" in
  match baseSymbols with
  | None ->
      (* Standalone construction already includes all checked names and
         proves the scope contracts for the complete program. *)
      let registries =
        construct (fun () ->
            AST_to_SSA.buildRegistriesWithTrace phaseRecorder symbols
              moduleRegistry typeDefs aliasReg resolvedFunctions)
      in
      (registries, registries, resolvedFunctions)
  | Some baseSymbols ->
      let local =
        construct (fun () ->
            AST_to_SSA.buildOverlayRegistriesWithTrace ~base:baseRegistries
              phaseRecorder symbols moduleRegistry typeDefs aliasReg
              resolvedFunctions)
      in
      let merged =
        measure "AST -> SSA Registry: Base Overlay Merge" (fun () ->
            AST_to_SSA.mergeRegistriesWithTrace phaseRecorder baseRegistries local)
      in
      let merged =
        List.fold_left
          (fun (registries : AST_to_SSA.registries) (id, name) ->
            {
              registries with
              AST_to_SSA.functionIds =
                M.add name id registries.AST_to_SSA.functionIds;
              functionNames =
                FunctionIdMap.addName id name registries.AST_to_SSA.functionNames;
            })
          merged
          (C.functionsAddedSince baseSymbols symbols)
      in
      (merged, local, resolvedFunctions)

type declarationConversion = {
  libraryShapes : ValueRendering.shapes;
  specRegistry : SpecializationIdentity.specRegistry;
  symbols : C.symbols;
  functions : SSAANF.functionDef list;
  registries : AST_to_SSA.registries;
  localReturnTypes : (string * AST.semanticType) FunctionIdMap.t;
}

let splitDeclarations program =
  let _, topLevels = C.viewProgram program in
  let expressions =
    List.filter_map
      (function C.Expression expr -> Some expr | _ -> None)
      topLevels
  in
  if expressions <> [] then
    Error
      ("Declaration-only program must not contain entry expressions; found "
      ^ string_of_int (List.length expressions))
  else
    Ok
      ( List.filter_map
          (function
            | C.TypeDef (_, definition) -> Some (C.semanticTypeDef definition)
            | _ -> None)
          topLevels,
        List.filter_map
          (function C.FunctionDef definition -> Some definition | _ -> None)
          topLevels )

let convertTypedDeclarationsWithTrace recorder baseContext mode env typedProgram
    =
  let typedProgram =
    match baseContext with
    | None -> typedProgram
    | Some (context : X.pipelineContext) ->
        let sourceSymbols = C.programSymbols typedProgram in
        let symbols, tops =
          C.composeTopLevels sourceSymbols context.X.symbols
            (C.programTopLevels typedProgram)
        in
        C.programFromCheckedParts (symbols, tops)
  in
  let moduleRegistry =
    match baseContext with
    | Some context -> context.X.registries.AST_to_SSA.moduleRegistry
    | None -> DarkStdlib.buildModuleRegistry ()
  in
  let baseRegistries =
    match baseContext with
    | Some context -> context.X.registries
    | None -> emptyRegistries moduleRegistry
  in
  let symbols = C.programSymbols typedProgram in
  (* Composing the checked declarations already merged the two catalogs. *)
  let baseRegistries =
    {
      baseRegistries with
      AST_to_SSA.functionIds = C.functionIds symbols;
      functionNames = C.functionNames symbols;
    }
  in
  let baseFuncNames =
    match baseContext with
    | Some context -> context.X.baseFuncNames
    | None -> X.buildBaseFuncNames baseRegistries
  in
  let baseFunctions =
    match baseContext with
    | Some context -> context.X.lambdaLiftFunctions
    | None ->
        X.buildLambdaLiftFunctionCatalog baseRegistries baseFuncNames
          (extractReturnTypes baseRegistries.AST_to_SSA.funcReg)
  in
  let baseTypeReg, baseVariantLookup =
    match baseContext with
    | Some context ->
        (context.X.lambdaLiftTypeReg, context.X.lambdaLiftVariantLookup)
    | None ->
        LiftFunctions.prepareLambdaLiftBaseTypes
          baseRegistries.AST_to_SSA.typeReg
          baseRegistries.AST_to_SSA.variantLookup
  in
  let inheritedValues =
    match baseContext with
    | Some context -> context.X.checkedValues
    | None -> M.empty
  in
  let definitions =
    let local = SpecializationIdentity.extractGenericFuncDefs typedProgram in
    match baseContext with
    | Some context -> M.fold M.add local context.X.genericFuncDefs
    | None -> local
  in
  let isCompiled name = S.mem name baseFuncNames in
  let prepare = Monomorphization.ComparisonHelpers { env; isCompiled } in
  let available =
    match baseContext with
    | None -> SpecializationIdentity.SpecMap.empty
    | Some context -> context.X.specRegistry
  in
  let* specialized, specs =
    specializeProgram ~prepare ~available mode inheritedValues recorder
      typedProgram
  in
  let libraryShapes =
    match baseContext with
    | None -> ValueRendering.prepareShapes env
    | Some base -> base.X.libraryShapes
  in
  let* specialized, specRegistry =
    prepareDiagnosticRenderers libraryShapes env definitions isCompiled specs
      specialized
  in
  let* liftedProgram =
    prepareSpecializedProgramForSSA baseTypeReg baseVariantLookup baseFuncNames
      baseFunctions recorder specialized
  in
  let* typeDefs, functions = splitDeclarations liftedProgram in
  let baseSymbols = Option.map (fun context -> context.X.symbols) baseContext in
  let registries, localRegistries, resolvedFunctions =
    buildRegistriesForProgram recorder baseSymbols
      (C.programSymbols liftedProgram)
      baseRegistries typeDefs functions
  in
  let ownershipTiming name elapsed =
    PipelineDiagnostics.recordPassTiming recorder name elapsed
  in
  let* converted =
    AST_to_SSA.convertFunctionsWithOwnershipWithTrace (Some ownershipTiming)
      (C.programSymbols liftedProgram)
      registries (ANF.VarGen 0) resolvedFunctions
  in
  let symbols =
    List.fold_left
      (fun symbols (func : SSAANF.functionDef) ->
        C.registerGeneratedFunction func.SSAANF.name func.SSAANF.id symbols)
      (C.programSymbols liftedProgram)
      converted.AST_to_SSA.functions
  in
  let registries =
    {
      registries with
      AST_to_SSA.functionIds =
        List.fold_left
          (fun ids (func : SSAANF.functionDef) ->
            M.add func.SSAANF.name func.SSAANF.id ids)
          registries.AST_to_SSA.functionIds converted.AST_to_SSA.functions;
      functionNames =
        List.fold_left
          (fun names (func : SSAANF.functionDef) ->
            FunctionIdMap.add func.SSAANF.id func.SSAANF.name names)
          registries.AST_to_SSA.functionNames converted.AST_to_SSA.functions;
      funcReg =
        SSAANF.extendRegistry converted.AST_to_SSA.functions registries.AST_to_SSA.funcReg;
      funcParams =
        List.fold_left
          (fun parameters (func : SSAANF.functionDef) ->
            let args =
              List.mapi
                (fun index (param : ANF.typedParam) ->
                  ("arg" ^ string_of_int index, param.ANF.typ))
                func.SSAANF.typedParams
            in
            M.add func.SSAANF.name args parameters)
          registries.AST_to_SSA.funcParams converted.AST_to_SSA.functions;
    }
  in
  Ok
    {
      symbols;
      libraryShapes;
      specRegistry;
      functions = converted.AST_to_SSA.functions;
      registries;
      localReturnTypes = extractReturnTypes localRegistries.AST_to_SSA.funcReg;
    }

let convertTypedDeclarations baseContext mode env program =
  convertTypedDeclarationsWithTrace None baseContext mode env program

type dependencies =
  | WholeProgram of SpecializationIdentity.genericFuncDefs option
  | WithLibrary of SpecializationIdentity.specializationResult * K.t

type userPlan = {
  baseContext : X.pipelineContext;
  typeCheckEnv : Types.typeCheckEnv;
  program : C.program;
  dependencies : dependencies;
}

(* Test programs link against their preamble and library. Full programs
   specialize locally to preserve their optimization boundary. *)
let providedHelper baseContext = function
  | Monomorphize _ -> fun _ -> false
  | ReplaceTypeApps _ -> fun name -> S.mem name baseContext.X.baseFuncNames

(* Discover after JSON planning, rendering and inherited value import. Those
   steps can all introduce uses absent from a file's preamble. *)
let planUserProgram (baseContext : X.pipelineContext) mode
    (typeCheckEnv : Types.typeCheckEnv) recorder typedProgram =
  let sourceSymbols = C.programSymbols typedProgram in
  let symbols, topLevels =
    measure recorder "AST -> SSA Symbol Import" (fun () ->
        C.composeDeclaredTopLevels sourceSymbols baseContext.X.symbols
          (C.programTopLevels typedProgram))
  in
  let* () =
    DictionaryFunctionKeys.check baseContext.X.keyFunctions symbols
      typeCheckEnv.Types.aliasReg typeCheckEnv.Types.indexedTypeReg
      typeCheckEnv.Types.indexedSumTypeReg topLevels
  in
  let symbols, topLevels =
    CheckedMaterializeHelpers.materializeEqHelpersInTopLevelsWithIndexedSums
      ~isCompiled:(providedHelper baseContext mode)
      symbols typeCheckEnv.Types.aliasReg typeCheckEnv.Types.indexedTypeReg
      typeCheckEnv.Types.variantLookup typeCheckEnv.Types.indexedSumTypeReg
      topLevels
  in
  let typedProgram = C.programFromCheckedParts (symbols, topLevels) in
  (* Required value bodies participate in dependency planning, including generic
     calls inside their initializers. Importing them after this step leaves
     those calls outside the specialization registry. *)
  let typedProgram =
    importInheritedValues recorder baseContext.X.checkedValues typedProgram
  in
  measure recorder "AST -> SSA Dependency Planning" (fun () ->
      let local = SpecializationIdentity.extractGenericFuncDefs typedProgram in
      let definitions = M.fold M.add local baseContext.X.genericFuncDefs in
      let program = StaticCallReduction.reduce definitions typedProgram in
      let* dependencies =
        match mode with
        | Monomorphize defs -> Ok (WholeProgram defs)
        | ReplaceTypeApps available ->
            (* Reduction can change a generic body, but cannot add declarations. *)
            let local =
              if M.is_empty local then local
              else SpecializationIdentity.extractGenericFuncDefs program
            in
            let* plan =
              Monomorphization.planDependencies ~available ~local
                ~inherited:baseContext.X.genericFuncDefs program
            in
            Ok
              (WithLibrary
                 (plan.Monomorphization.local, plan.Monomorphization.inherited))
      in
      Ok { baseContext; typeCheckEnv; program; dependencies })

let missingSpecs registry pending =
  K.filter
    (fun key -> not (SpecializationIdentity.SpecMap.mem key registry))
    pending

(* An expression checked against the library alone can use its expanded
   registry immediately. Keep caller declarations and open instantiations
   out of the library, including types introduced by package imports. *)
let extendForExpression extend (library : X.stdlibResult) plan =
  let module SI = SpecializationIdentity in
  match plan.dependencies with
  | WholeProgram _ -> Ok (library, plan)
  | WithLibrary (local, requests) ->
      let missing = missingSpecs local.SI.specRegistry requests in
      if
        K.is_empty missing
        || local.SI.specializedFuncs <> []
        || List.exists
             (function C.TypeDef _ -> true | _ -> false)
             (C.programTopLevels plan.program)
      then Ok (library, plan)
      else
        let closed =
          K.filter
            (fun (_, args) ->
              List.for_all
                (fun typ -> Types.collectTypeVarsInType typ [] = [])
                args)
            missing
        in
        if K.is_empty closed then Ok (library, plan)
        else
          let* (library : X.stdlibResult) = extend library closed in
          let baseContext = library.X.context in
          let symbols =
            C.includeAllocatedFunctionNames baseContext.X.symbols
              local.SI.symbols
          in
          let local =
            { local with SI.symbols; specRegistry = baseContext.X.specRegistry }
          in
          let dependencies = WithLibrary (local, requests) in
          let program =
            C.programFromCheckedParts (symbols, C.programTopLevels plan.program)
          in
          Ok (library, { plan with baseContext; program; dependencies })

let materializeDependencies plan
    (local : SpecializationIdentity.specializationResult) missing =
  let { baseContext; typeCheckEnv; _ } = plan in
  let initialSymbols, functions =
    SpecializationIdentity.importSpecializedFunctions
      local.SpecializationIdentity.symbols
      local.SpecializationIdentity.specializedFuncs
  in
  let items =
    List.map (fun fn -> C.FunctionDef fn) functions
    @ C.programTopLevels plan.program
  in
  let localNames =
    List.filter_map
      (function C.FunctionDef fn -> Some fn.C.name | _ -> None)
      items
    |> S.of_list
  in
  let isKnown localNames name =
    S.mem name localNames || S.mem name baseContext.X.baseFuncNames
  in
  let rec materialize symbols registry localNames missing accFunctions =
    if K.is_empty missing then Ok (registry, accFunctions, symbols)
    else
      let* specialization =
        Monomorphization.specializeFromSpecs ~available:registry symbols
          baseContext.X.genericFuncDefs missing
      in
      let combined = specialization.SpecializationIdentity.specRegistry in
      let symbols, specializedFunctions =
        SpecializationIdentity.importSpecializedFunctions
          specialization.SpecializationIdentity.symbols
          specialization.SpecializationIdentity.specializedFuncs
      in
      let specializedTopLevels =
        List.filter
          (fun (fn : C.functionDef) -> not (isKnown localNames fn.C.name))
          specializedFunctions
        |> List.map (fun fn -> C.FunctionDef fn)
      in
      (* Rendering a duplicate key can itself instantiate collection
         operations. Discover those dependencies in the same closure
         as the insertion specialization that requested the renderer. *)
      let symbols, specializedTopLevels =
        C.programFromCheckedParts (symbols, specializedTopLevels)
        |> ValueRendering.rewriteDiagnosticRenderers
             ~isCompiled:(isKnown localNames) baseContext.X.libraryShapes
             typeCheckEnv
        |> C.viewProgram
      in
      let symbols, materializedTopLevels =
        CheckedMaterializeHelpers.materializeEqHelpersInTopLevelsWithIndexedSums
          ~isCompiled:(isKnown localNames) symbols typeCheckEnv.Types.aliasReg
          typeCheckEnv.Types.indexedTypeReg typeCheckEnv.Types.variantLookup
          typeCheckEnv.Types.indexedSumTypeReg specializedTopLevels
      in
      let newFunctions =
        List.filter_map
          (function
            | C.FunctionDef fn when not (isKnown localNames fn.C.name) ->
                Some fn
            | _ -> None)
          materializedTopLevels
      in
      let nextNames =
        List.fold_left
          (fun names (fn : C.functionDef) -> S.add fn.C.name names)
          localNames newFunctions
      in
      let nextSpecs =
        C.programFromCheckedParts (symbols, materializedTopLevels)
        |> collectLocalSpecs baseContext.X.genericFuncDefs
        |> missingSpecs combined
      in
      materialize symbols combined nextNames nextSpecs
        (accFunctions @ newFunctions)
  in
  let* combined, newFunctions, symbols =
    materialize initialSymbols local.SpecializationIdentity.specRegistry
      localNames missing []
  in
  let program =
    C.programFromCheckedParts
      (symbols, List.map (fun fn -> C.FunctionDef fn) newFunctions @ items)
  in
  let names =
    List.map (fun (fn : C.functionDef) -> fn.C.id) newFunctions |> F.of_list
  in
  Ok (program, ReplaceTypeApps combined, names)

let lowerUserProgram ?work recorder plan =
  let { baseContext; typeCheckEnv; program; dependencies } = plan in
  let* typedProgram, mode, nonInlineableFunctionNames =
    match dependencies with
    | WholeProgram defs -> Ok (program, Monomorphize defs, F.empty)
    | WithLibrary (local, requests) ->
        let registry = local.SpecializationIdentity.specRegistry in
        Option.iter
          (fun producer -> CompilationWork.requests producer registry requests)
          work;
        measure recorder "AST -> SSA Dependency Materialization" (fun () ->
            let missing = missingSpecs registry requests in
            if
              local.SpecializationIdentity.specializedFuncs = []
              && K.is_empty missing
            then Ok (program, ReplaceTypeApps registry, F.empty)
            else materializeDependencies plan local missing)
  in
  let typedProgram =
    ValueRendering.rewriteDiagnosticRenderers
      ~isCompiled:(providedHelper baseContext mode)
      baseContext.X.libraryShapes typeCheckEnv typedProgram
  in
  (* Specializing can reach inspect and interpolation renderers that the
     rewrite above has not seen; render them as the program closes. A
     program reaching none is left as it is. *)
  let pending program =
    List.exists
      (function
        | C.FunctionDef func -> (
            List.exists
              (fun prefix -> String.starts_with ~prefix func.C.name)
              [ "Darklang.Stdlib.inspect_"; "Darklang.Stdlib.__interpolate_" ]
            &&
            match func.C.body with
            | C.Call (_, args) -> (
                match NonEmptyList.toList args with
                | [ C.StringLiteral _ ] -> true
                | _ -> false)
            | _ -> false)
        | _ -> false)
      (C.programTopLevels program)
  in
  (* Specialized bodies can also compare values of the program's own types
     (Dict.isEmpty at Dict<String, T>), so their equality helpers are
     materialized on every round. *)
  let prepare program =
    let program =
      if not (pending program) then program
      else
        ValueRendering.rewriteDiagnosticRenderers
          ~isCompiled:(providedHelper baseContext mode)
          baseContext.X.libraryShapes typeCheckEnv program
    in
    let symbols, tops = C.viewProgram program in
    let symbols, tops =
      CheckedMaterializeHelpers.materializeEqHelpersInTopLevelsWithIndexedSums
        ~isCompiled:(providedHelper baseContext mode)
        symbols typeCheckEnv.Types.aliasReg typeCheckEnv.Types.indexedTypeReg
        typeCheckEnv.Types.variantLookup typeCheckEnv.Types.indexedSumTypeReg
        tops
    in
    C.programFromCheckedParts (symbols, tops)
  in
  let* liftedProgram =
    measure recorder "AST -> SSA Program Preparation" (fun () ->
        prepareProgramForSSA ~prepare ~available:baseContext.X.specRegistry mode
          baseContext.X.lambdaLiftTypeReg baseContext.X.lambdaLiftVariantLookup
          baseContext.X.baseFuncNames baseContext.X.lambdaLiftFunctions
          baseContext.X.checkedValues recorder typedProgram)
  in
  let* ( symbols,
         registries,
         localRegistries,
         resolvedFunctions,
         localReturnTypes,
         expr ) =
    measure recorder "AST -> SSA Registry Construction" (fun () ->
        let* typeDefs, functions, expr =
          AST_to_SSA.splitTopLevels liftedProgram
        in
        let registries, localRegistries, resolvedFunctions =
          buildRegistriesForProgram recorder
            (Some baseContext.X.symbols)
            (C.programSymbols liftedProgram)
            baseContext.X.registries typeDefs functions
        in
        Ok
          ( C.programSymbols liftedProgram,
            registries,
            localRegistries,
            resolvedFunctions,
            extractReturnTypes localRegistries.AST_to_SSA.funcReg,
            expr ))
  in
  let* converted =
    measure recorder "AST -> SSA Dependency Conversion" (fun () ->
        let ownershipTiming name elapsed =
          PipelineDiagnostics.recordPassTiming recorder name elapsed
        in
        AST_to_SSA.convertFunctionsWithOwnershipWithTrace (Some ownershipTiming)
          symbols registries (ANF.VarGen 0) resolvedFunctions)
  in
  let* mainExpr =
    measure recorder "AST -> SSA Expression Conversion" (fun () ->
        AST_to_SSA.lowerMainExpression registries converted.AST_to_SSA.varGen expr)
  in
  let convertedFuncReg =
    SSAANF.extendRegistry converted.AST_to_SSA.functions registries.AST_to_SSA.funcReg
  in
  let convertedReturnTypes =
    List.fold_left
      (fun returns (func : SSAANF.functionDef) ->
        FunctionIdMap.add func.SSAANF.id
          (func.SSAANF.name, func.SSAANF.returnType)
          returns)
      localReturnTypes converted.AST_to_SSA.functions
  in
  let nonInlineableFunctionNames =
    F.union nonInlineableFunctionNames
      (FunctionIdMap.keys converted.AST_to_SSA.ownershipContracts
      |> List.of_seq |> F.of_list)
  in
  Ok
    {
      AST_to_SSA.symbols;
      userFunctions = converted.AST_to_SSA.functions;
      ownershipContracts = converted.AST_to_SSA.ownershipContracts;
      scopeContracts = registries.AST_to_SSA.scopeContracts;
      inertFunctionScopes = registries.AST_to_SSA.inertFunctionScopes;
      nonInlineableFunctionNames;
      mainExpr;
      typeReg = registries.AST_to_SSA.typeReg;
      typeNames = registries.AST_to_SSA.typeNames;
      releaseTypes = registries.AST_to_SSA.releaseTypes;
      recordTypeParamsReg = registries.AST_to_SSA.recordTypeParamsReg;
      variantLookup = registries.AST_to_SSA.variantLookup;
      sumMetadata = registries.AST_to_SSA.sumMetadata;
      localRecordFieldsReg =
        localRegistries.AST_to_SSA.releaseTypes.MemoryPlanning.recordFields;
      localVariantLookup = localRegistries.AST_to_SSA.variantLookup;
      funcReg = convertedFuncReg;
      functionIds = registries.AST_to_SSA.functionIds;
      functionNames = registries.AST_to_SSA.functionNames;
      localReturnTypes = convertedReturnTypes;
      funcParams = registries.AST_to_SSA.funcParams;
      moduleRegistry = registries.AST_to_SSA.moduleRegistry;
      recursiveMembers = registries.AST_to_SSA.recursiveMembers;
    }

let convertTypedProgramToUserOnlyWithTrace context recorder program =
  let* plan =
    planUserProgram context (Monomorphize (Some context.X.genericFuncDefs))
      context.X.typeCheckEnv recorder program
  in
  lowerUserProgram recorder plan

let convertTypedProgramToUserOnly context program =
  convertTypedProgramToUserOnlyWithTrace context None program

(* Try to delete a file, ignoring any errors. *)
let tryDeleteFile path = try Sys.remove path with _ -> ()

(* Try to start a process, returning Result instead of throwing. *)
type processStartInfo = {
  fileName : string;
  arguments : string list;
  environment : (string * string) list;
  stdin : Unix.file_descr;
  stdout : Unix.file_descr;
  stderr : Unix.file_descr;
}

let tryStartProcess info =
  try
    let env =
      Array.to_list (Unix.environment ())
      |> List.filter_map (fun entry ->
          match String.index_opt entry '=' with
          | Some index ->
              Some
                ( String.sub entry 0 index,
                  String.sub entry (index + 1) (String.length entry - index - 1)
                )
          | None -> None)
      |> M.of_list
    in
    let env =
      List.fold_left
        (fun env (name, value) -> M.add name value env)
        env info.environment
      |> M.bindings
      |> List.map (fun (name, value) -> name ^ "=" ^ value)
      |> Array.of_list
    in
    Ok
      (ProgramFile.starting (fun () ->
           Unix.create_process_env info.fileName
             (Array.of_list (info.fileName :: info.arguments))
             env info.stdin info.stdout info.stderr))
  with
  | Unix.Unix_error (error, _, _) ->
      Error
        ("An error occurred trying to start process '" ^ info.fileName
       ^ "' with working directory '" ^ Sys.getcwd () ^ "'. "
       ^ Unix.error_message error)
  | Invalid_argument message | Failure message | Sys_error message ->
      Error message
