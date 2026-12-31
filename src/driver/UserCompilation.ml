(* UserCompilation.ml - Compile a user source unit through the typed pipeline stages. *)
[@@@warning "-4"]

module X = CompilationContexts
module P = PackageCatalog
module O = CompilerOptions
module R = AST_to_SSA
module C = FunctionSummary
module M = StringOrder.Map
module S = StringOrder.Set
module F = SpecializationIdentity.FunctionSet

let ( let* ) = Result.bind
let log verbosity level text = if verbosity >= level then Output.println text

(* Every unambiguous entry in the prepared library's summary index
   already points at the allocated function. Resolve just the reachable
   IDs. When multiple bodies share an ID, keep all in declaration order. *)
let reachableStdlib (stdlib : X.stdlibResult) userGraph userFunctions =
  let roots =
    DeadCodeElimination.directCallsFromFunctions userGraph userFunctions
    |> F.filter (fun id ->
        FunctionIdMap.containsKey id stdlib.X.stdlibCallGraph)
  in
  let reachable =
    DeadCodeElimination.findReachable stdlib.X.stdlibCallGraph roots
  in
  let rec resolve found = function
    | [] -> found
    | id :: rest -> (
        match FunctionIdMap.tryFind id stdlib.X.callGraphSummaries with
        | Some { C.version = Some version; _ } ->
            resolve (version.C.body :: found) rest
        | None when not (FunctionIdMap.containsKey id stdlib.X.stdlibCallGraph)
          ->
            resolve found rest
        | Some { C.version = None; _ } | None ->
            List.filter
              (fun (func : LIR.functionDef) -> F.mem func.LIR.id reachable)
              stdlib.X.allocatedFunctions)
  in
  resolve [] (F.elements reachable)

let roundOne value =
  let scaled = value *. 10. in
  let lower = Float.floor scaled in
  (if scaled -. lower = 0.5 then
     if Float.rem lower 2. = 0. then lower else lower +. 1.
   else Float.round scaled)
  /. 10.

let detail verbosity value =
  log verbosity 2 ("        " ^ FloatFormat.roundTrip (roundOne value) ^ "ms")

(* Full programs optimize concrete generic bodies together with their callers.
   A direct call to a shared equality dependency (e.g. the list tail used
   in a match) uses its library implementation. If another specialization
   needs that dependency, keep it in the same optimization group as the
   equality helpers below. Test expressions use the prepared library. *)
let programSpecializations bodies shared functions entry =
  let rec visit seen acc = function
    | [] -> acc
    | id :: pending when F.mem id seen -> visit seen acc pending
    | id :: pending -> (
        let seen = F.add id seen in
        match FunctionIdMap.tryFind id bodies with
        | None -> visit seen acc pending
        | Some func ->
            let calls = SSACallGraph.addReferences func F.empty in
            visit seen (func :: acc) (F.elements calls @ pending))
  in
  let local =
    List.fold_left
      (fun ids (func : SSAANF.functionDef) -> F.add func.SSAANF.id ids)
      F.empty functions
  in
  let roots = SSACallGraph.referencesFromFunctions (entry :: functions) in
  visit local [] (F.elements (F.diff roots shared))

let compileUserWithPlan ~share ?writtenSources (plan : P.userCompilePlan) =
  let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
  let elapsed () =
    (Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start
  in
  let record = PipelineDiagnostics.recordPassTiming plan.P.passTimingRecorder in
  let result =
    try
      (* Pass 1: Parse user code. *)
      log plan.P.verbosity 1 plan.P.labels.P.parse;
      let parseResult =
        P.parseWrittenSourceProgram ?writtenSources plan.P.allowInternal true
          plan.P.sources
        |> fun original ->
        Result.bind original (fun parsed ->
            match plan.P.packageManager with
            | None -> Ok (parsed, [], [])
            | Some config -> (
                let* packages, savedMethods, savedBounds =
                  PackageManager.resolveWritten
                    ~packageLocations:
                      (Option.fold ~none:S.empty
                         ~some:WrittenChecking.packageLocations
                         plan.P.baseContext.X.writtenEnvironment)
                    ~knownTraits:
                      ( CheckedAST.traitCatalog plan.P.baseContext.X.symbols
                      |> fun catalog ->
                        M.bindings catalog.TraitCatalog.dispatches
                        |> List.map (fun (name, _) ->
                            String.concat "."
                              (List.rev
                                 (List.tl
                                    (List.rev (String.split_on_char '.' name)))))
                        |> List.sort_uniq String.compare )
                    config plan.P.baseContext.X.typeCheckEnv.Types.resolutionEnv
                    parsed
                in
                (* -vv shows each rendered package unit, whose line and
                   column a diagnostic names. *)
                if plan.P.verbosity >= 2 then
                  List.iter
                    (fun (package : PackageManager.resolvedSource) ->
                      prerr_endline
                        ("--- package unit " ^ package.PackageManager.name
                       ^ "\n" ^ package.PackageManager.source))
                    packages;
                let packages =
                  List.map
                    (fun (package : PackageManager.resolvedSource) ->
                      {
                        X.name = package.PackageManager.name;
                        purpose = NameSyntax.SourceUnitPurpose.Package;
                        source = package.PackageManager.source;
                      })
                    packages
                in
                match
                  NonEmptyList.tryFromList
                    (packages @ NonEmptyList.toList plan.P.sources)
                with
                | Some sources ->
                    let writtenSources =
                      Option.map
                        (fun originals ->
                          List.map (fun _ -> None) packages @ originals)
                        writtenSources
                    in
                    Result.map
                      (fun parsed -> (parsed, savedMethods, savedBounds))
                      (P.parseWrittenSourceProgram ?writtenSources
                         plan.P.allowInternal true sources)
                | None ->
                    Error "Package resolution produced an empty source program"))
      in
      let parseTime = elapsed () in
      record "Parse" parseTime;
      detail plan.P.verbosity parseTime;
      let* parsed, savedMethods, savedBounds =
        Result.map_error (fun error -> "Parse error: " ^ error) parseResult
      in
      (* Pass 1.5: Type Checking (user code with base TypeCheckEnv). *)
      log plan.P.verbosity 1 plan.P.labels.P.typeCheck;
      let checking =
        WrittenChecking.checkSourceUnitsWithBase ~savedMethods ~savedBounds
          plan.P.baseContext.X.writtenEnvironment plan.P.allowInternal true
          parsed
        |> Result.map (fun (typ, program, _) ->
            let base = plan.P.baseContext.X.typeCheckEnv in
            let env =
              match CheckedAST.programTopLevels program with
              | [ CheckedAST.Expression _ ] ->
                  let symbols = CheckedAST.programSymbols program in
                  (* Lowering needs this entry's symbols. All declaration
                     lookups are already present in the base environment. *)
                  {
                    base with
                    Types.typeCatalog = CheckedAST.typeCatalog symbols;
                    functionCatalog = CheckedAST.functionCatalog symbols;
                  }
              | _ ->
                  Types.mergeTypeCheckEnv base
                    (WrittenChecking.typeCheckEnvironment program)
            in
            (typ, program, env))
      in
      let typeTime = elapsed () -. parseTime in
      record "Type Checking" typeTime;
      detail plan.P.verbosity typeTime;
      let* programType, typed, env = checking in
      let* () =
        if
          plan.P.mode = O.FullProgram
          && programType <> AST.TUnit && programType <> AST.TInt64
          && programType <> AST.TInt
        then
          Error
            ("File entry expression must return Unit, BigInt, or Int64; got "
            ^ CheckingDiagnostics.typeToString programType)
        else Ok ()
      in
      let jsonStart = elapsed () in
      let* planned =
        JsonPlanning.rewriteProgram
          ~generics:plan.P.baseContext.X.genericFuncDefs env typed
      in
      record "JSON Planning" (elapsed () -. jsonStart);
      let renderStart = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
      let plannedType = Types.resolveType env.Types.aliasReg programType in
      let rendered, boundary =
        if plan.P.mode = O.FullProgram then (planned, plannedType)
        else if plannedType = AST.TUnit then (planned, AST.TUnit)
        else
          ( ValueRendering.rewriteProgram
              ~isCompiled:(fun name ->
                S.mem name plan.P.baseContext.X.baseFuncNames)
              ~probe:
                (plan.P.options.O.nativeLayoutProbe <> O.NoNativeLayoutProbe)
              env.Types.indexedTypeReg env.Types.indexedSumTypeReg plannedType
              planned,
            AST.TString )
      in
      record "Value Rendering"
        ((Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. renderStart);
      if plan.P.verbosity >= 3 then (
        Output.println
          ("Program type: " ^ CheckingDiagnostics.typeToString programType);
        Output.println "");
      (* Pass 2: AST → SSA (user only). *)
      log plan.P.verbosity 1 plan.P.labels.P.anf;
      let catalogStart = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
      let materialized =
        P.materializePackageValueCatalog plan.P.baseContext
          plan.P.options.O.warnings plan.P.packageValues rendered
      in
      record "AST -> SSA Package Catalog"
        ((Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. catalogStart);
      let work =
        Option.map
          (fun report ->
            CompilationWork.start report
              (CompilationWork.Program plan.P.sources.NonEmptyList.head.X.name))
          plan.P.stdlib.X.work
      in
      let converted =
        let* program = materialized in
        let* dependencies =
          SourcePreparation.planUserProgram plan.P.baseContext
            plan.P.monomorphization env plan.P.passTimingRecorder program
        in
        let* plan, dependencies =
          if not share then Ok (plan, dependencies)
          else
            let* stdlib, dependencies =
              StdlibCompilation.extendForExpression
                ~sourceFile:plan.P.sources.NonEmptyList.head.X.name
                plan.P.passTimingRecorder plan.P.stdlib dependencies
            in
            Ok
              ( {
                  plan with
                  P.stdlib;
                  baseContext = stdlib.X.context;
                  externalInlineCandidates = stdlib.X.stdlibInlineCandidates;
                },
                dependencies )
        in
        let* user =
          SourcePreparation.lowerUserProgram ?work plan.P.passTimingRecorder
            dependencies
        in
        Ok (plan, user)
      in
      let anfTime = elapsed () -. parseTime -. typeTime in
      record "AST -> SSA" anfTime;
      detail plan.P.verbosity anfTime;
      let* plan, user =
        Result.map_error (fun error -> "SSA lowering error: " ^ error) converted
      in
      Option.iter
        (fun report -> CompilationWork.ssa report user.R.userFunctions)
        work;
      let functions =
        List.filter
          (fun (func : SSAANF.functionDef) ->
            not (S.mem func.SSAANF.name plan.P.skipFunctionNames))
          user.R.userFunctions
      in
      let entryName = "__dark_compiler_program_entry" in
      let entryId = AST.namedFunctionId entryName in
      let startId = AST.namedFunctionId "_start" in
      let registry = R.registriesOfUserOnly user in
      let* entry =
        R.synthesizeEntryFunction registry entryId entryName boundary
          user.R.mainExpr
      in
      let functions =
        match plan.P.mode with
        | O.TestExpression -> functions
        | O.FullProgram ->
            programSpecializations plan.P.stdlib.X.specializationBodies
              plan.P.stdlib.X.equalityDependencies functions entry
            @ functions
      in
      let roots =
        List.filter_map
          (fun (func : SSAANF.functionDef) ->
            if
              Text.startsWith func.SSAANF.name "__dark_json_"
              || Text.startsWith func.SSAANF.name "__dark_eq_"
              || plan.P.mode = O.FullProgram
                 && F.mem func.SSAANF.id plan.P.stdlib.X.equalityDependencies
              || F.mem func.SSAANF.id user.R.nonInlineableFunctionNames
            then Some func.SSAANF.id
            else None)
          functions
        |> F.of_list
      in
      let sourceGraph = lazy (SSACallGraph.build functions) in
      let dependencyNames =
        if F.is_empty roots then F.empty
        else CallGraphReachability.findReachable (Lazy.force sourceGraph) roots
      in
      let dependencies, programFunctions =
        List.partition
          (fun (func : SSAANF.functionDef) -> F.mem func.SSAANF.id dependencyNames)
          functions
      in
      if plan.P.emitFunctionEvents && plan.P.verbosity >= 3 then (
        Output.println
          ("  [COMPILE] "
          ^ string_of_int (List.length programFunctions)
          ^ " program functions compiled fresh");
        List.iter
          (fun (func : SSAANF.functionDef) ->
            Output.println ("    - " ^ func.SSAANF.name))
          functions);
      let reserved =
        List.exists
          (fun (func : SSAANF.functionDef) -> func.SSAANF.name = entryName)
          functions
      in
      let returns =
        X.mergeReturnTypes plan.P.baseContext.X.returnTypes
          user.R.localReturnTypes
      in
      let projectionStart = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
      let projected =
        C.projectMirRegistryOverlay plan.P.baseContext.X.projectedMirRegistries
          user.R.localVariantLookup user.R.localRecordFieldsReg
      in
      record "MIR Registry Projection Preparation"
        ((Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. projectionStart);
      let merge = C.mergeFunctionSummaries in
      let direct =
        List.fold_left
          (fun calls (func : SSAANF.functionDef) ->
            match FunctionIdMap.tryFind func.SSAANF.id (Lazy.force sourceGraph) with
            | Some references -> F.union calls references
            | None -> Crash.crash "Missing graph entry for a local dependency")
          F.empty dependencies
      in
      let relevant =
        List.fold_left
          (fun ids graph ->
            F.union ids (CallGraphReachability.findReachable graph direct))
          direct
          [ plan.P.stdlib.X.stdlibSsaCallGraph; plan.P.prebuiltCallGraph ]
      in
      let select summaries =
        F.fold
          (fun id values ->
            match FunctionIdMap.tryFind id summaries with
            | Some summary -> FunctionIdMap.add id summary values
            | None -> values)
          relevant FunctionIdMap.empty
      in
      let known =
        merge
          (select plan.P.stdlib.X.callGraphSummaries)
          (select plan.P.prebuiltCallGraphSummaries)
      in
      let compiledApart id =
        FunctionIdMap.containsKey id plan.P.stdlib.X.callGraphSummaries
        || FunctionIdMap.containsKey id plan.P.prebuiltCallGraphSummaries
      in
      let build ?resultOutput registry candidates optimizations noInline
          funcs ownership early =
        (* The stdlib's prebuilt copies of instantiated functions keep their
           signatures; the program must call them the same way. *)
        SSAPipeline.buildSSA ~compiledApart ?resultOutput
          ~summarizeInitial:(fun _ -> ())
          plan.P.verbosity plan.P.options elapsed registry
          InliningCommon.defaultConfig candidates optimizations noInline funcs
          ownership early plan.P.passTimingRecorder
      in
      let compileDependencies () =
        (* The entry and its calls are compiled separately. Their absence here
           must not make a recursive dependency's arguments appear uniform:
           shrinking its signature would change the ABI used by those callers. *)
        let* _, ssa, typeMap, (), (workers, contracts) =
          build registry plan.P.externalInlineCandidates
            plan.P.stdlib.X.stdlibFunctionIds user.R.nonInlineableFunctionNames
            dependencies user.R.ownershipContracts false
        in
        let* allocated, summaries =
          NativePipeline.lowerToAllocatedLirWithKnown ~contracts known
            plan.P.baseContext.X.target plan.P.verbosity plan.P.options elapsed
            plan.P.passTimingRecorder plan.P.labels.P.stageSuffix ssa typeMap
            registry (Some projected) returns
        in
        Ok (allocated, summaries, workers)
      in
      let* allocatedDependencies, dependencySummaries, workers =
        if dependencies = [] then Ok ([], FunctionIdMap.empty, [])
        else compileDependencies ()
      in
      let registry =
        {
          registry with
          R.funcReg = SSAANF.extendRegistry workers registry.R.funcReg;
        }
      in
      let returns =
        List.fold_left
          (fun returns (worker : SSAANF.functionDef) ->
            FunctionIdMap.add worker.SSAANF.id
              (worker.SSAANF.name, worker.SSAANF.returnType)
              returns)
          returns workers
      in
      let prune functions =
        if
          plan.P.treeShakeUserFunctions
          && not plan.P.options.O.disableFunctionTreeShaking
        then (
          let before = elapsed () in
          let calls = SSACallGraph.addReferences entry F.empty in
          let graph = FunctionIdMap.add entryId calls (Lazy.force sourceGraph) in
          let reachable =
            CallGraphReachability.findReachable graph (F.singleton entryId)
          in
          let functions =
            List.filter
              (fun (func : SSAANF.functionDef) -> F.mem func.SSAANF.id reachable)
              functions
          in
          record "Early Function Tree Shaking" (elapsed () -. before);
          functions)
        else functions
      in
      let programResult =
        if reserved then Error ("Function name '" ^ entryName ^ "' is reserved")
        else
          let resultOutput =
            match plan.P.mode with
            | O.FullProgram -> None
            | O.TestExpression -> Some entryId
          in
          let functions = entry :: programFunctions in
          let candidates =
            if plan.P.options.O.disableInlining then
              plan.P.externalInlineCandidates
            else
              SSAInlining.addDependencyProjections InliningCommon.defaultConfig
                user.R.ownershipContracts dependencies
                plan.P.externalInlineCandidates
          in
          build ?resultOutput registry candidates
            plan.P.stdlib.X.stdlibFunctionIds user.R.nonInlineableFunctionNames
            (prune functions) user.R.ownershipContracts true
      in
      let* _, ssa, programTypeMap, (), (_, contracts) = programResult in
      let through =
        merge
          (merge plan.P.stdlib.X.callGraphSummaries
             plan.P.prebuiltCallGraphSummaries)
          dependencySummaries
      in
      let graph = SSACallGraph.build ssa in
      let entrySet = F.singleton entryId in
      let reachable = CallGraphReachability.findReachable graph entrySet in
      let ssa =
        List.filter
          (fun (func : SSAANF.functionDef) -> F.mem func.SSAANF.id reachable)
          ssa
      in
      let afterTailCalls =
        if plan.P.options.O.disableInlining then Fun.id
        else
          SSAListPatterns.optimize ~compiledApart ~contracts
            registry.R.functionIds registry.R.funcReg
      in
      let resultId = ANF.TempId 0 in
      (* The launch initializer must run before any executable-state read,
         including reads in an inlined body or a separately compiled unit. *)
      let needsLaunchState =
        List.exists SSACallGraph.readsExecutableState ssa
        ||
        let dependencyGraph =
          DeadCodeElimination.buildCallGraph registry.R.functionIds
            allocatedDependencies
        in
        let launchGraph =
          FunctionIdMap.merge plan.P.stdlib.X.stdlibCallGraph
            plan.P.prebuiltCallGraph
        in
        let launchGraph = FunctionIdMap.merge launchGraph dependencyGraph in
        let launchGraph = FunctionIdMap.merge launchGraph graph in
        let reachable =
          CallGraphReachability.findReachable launchGraph entrySet
        in
        let readsState (func : LIR.functionDef) =
          F.mem func.LIR.id reachable
          && DeadCodeElimination.readsExecutableState func
        in
        F.exists
          (fun id -> F.mem id reachable)
          plan.P.stdlib.X.stdlibLaunchState
        || List.exists readsState allocatedDependencies
        || List.exists readsState plan.P.prebuiltSymbolicFunctions
      in
      let startFunction =
        let module S = SSAANF in
        let module Types = RcTypeFacts.TempMap in
        let entry = S.Label 0 in
        let operations = [ (resultId, ANF.Call (entryId, [])) ] in
        let types = Types.singleton resultId boundary in
        let operations, freshValueTypes =
          if not needsLaunchState then (operations, types)
          else
            match plan.P.stdlib.X.stdlibLaunchInitializer with
            | None -> Crash.crash "Missing executable launch initializer"
            | Some init ->
                let id = ANF.TempId 1 in
                let args =
                  List.map (fun _ -> ANF.UnitLiteral) init.X.parameterTypes
                in
                ( (id, ANF.Call (init.X.id, args)) :: operations,
                  Types.add id init.X.returnType types )
        in
        {
          S.id = startId;
          name = "_start";
          typedParams = [];
          returnType = boundary;
          returnOwnership = ANF.OwnedReturn;
          entry;
          blocks =
            S.LabelMap.singleton entry
              {
                S.label = entry;
                parameters = [];
                operations;
                terminator = S.Return (ANF.Var resultId);
              };
          freshValueTypes;
          entryRetained = [];
        }
      in
      let startRegistry =
        {
          registry with
          R.funcReg =
            FunctionIdMap.add entryId
              (entryName, AST.TFunction ([], boundary))
              registry.R.funcReg;
          funcParams = M.add entryName [] registry.R.funcParams;
        }
      in
      let startSsa =
        RcSSARefCountInsertion.insertBlockLocal
          (AST_to_SSA.typeContext startRegistry)
          RcValueFacts.TempSet.empty RcSSARefCountInsertion.Plain
          startFunction
      in
      let startTypeMap =
        RcTypeFacts.TempMap.to_seq startSsa.SSAANF.freshValueTypes
        |> ANF.TypeMap.ofSeq
      in
      let* allocated, summaries =
        NativePipeline.lowerToAllocatedLirWithKnownGroups ~contracts
          ~afterTailCalls through plan.P.baseContext.X.target plan.P.verbosity
          plan.P.options elapsed plan.P.passTimingRecorder
          plan.P.labels.P.stageSuffix
          [ (ssa, programTypeMap); ([ startSsa ], startTypeMap) ]
          startRegistry (Some projected)
          (FunctionIdMap.add entryId (entryName, boundary) returns)
      in
      let starts, programs =
        List.partition
          (fun (func : LIR.functionDef) -> func.LIR.id = startId)
          allocated
      in
      let allocatedUser = starts @ programs @ allocatedDependencies in
      Option.iter
        (fun report -> CompilationWork.allocated report allocatedUser)
        work;
      let allUser = plan.P.prebuiltSymbolicFunctions @ allocatedUser in
      let before = elapsed () in
      let callGraph =
        if plan.P.options.O.disableFunctionTreeShaking then FunctionIdMap.empty
        else
          FunctionIdMap.fold
            (fun graph id calls -> FunctionIdMap.add id calls graph)
            plan.P.prebuiltCallGraph
            (DeadCodeElimination.buildCallGraph user.R.functionIds allocatedUser)
      in
      record "Function Tree Shaking" (elapsed () -. before);
      let finalUser =
        if plan.P.treeShakeUserFunctions then (
          log plan.P.verbosity 1 "  [lir.tree-shake] Function Tree Shaking...";
          let before = elapsed () in
          let funcs =
            if plan.P.options.O.disableFunctionTreeShaking then allUser
            else
              FunctionTreeShaking.filterUserFunctionsWithCallGraph
                (Some "_start") callGraph allUser
          in
          record "Function Tree Shaking" (elapsed () -. before);
          funcs)
        else allUser
      in
      let finalUser =
        if
          (not plan.P.treeShakeUserFunctions)
          || plan.P.options.O.disableFunctionTreeShaking
        then finalUser
        else
          let byId =
            List.map
              (fun (func : LIR.functionDef) -> (func.LIR.id, func))
              allUser
            |> FunctionIdMap.ofList
          in
          let rec close reachable pending =
            if F.is_empty pending then reachable
            else
              let found =
                F.elements pending
                |> List.filter_map (fun id -> FunctionIdMap.tryFind id byId)
                |> List.fold_left
                     (fun ids func ->
                       F.union ids
                         (DeadCodeElimination.getCalledFunctions
                            user.R.functionIds func))
                     F.empty
                |> F.filter (fun id ->
                    FunctionIdMap.containsKey id byId
                    && not (F.mem id reachable))
              in
              close (F.union reachable found) found
          in
          let ids funcs =
            List.map (fun (func : LIR.functionDef) -> func.LIR.id) funcs
            |> F.of_list
          in
          let catalog =
            List.filter
              (fun (func : LIR.functionDef) ->
                func.LIR.name = "Builtin.pmFindValuesByValueType"
                || func.LIR.name = "Builtin.pmGetLocationsByValue"
                || Text.startsWith func.LIR.name "Builtin.pmEvaluateValue_")
              allUser
          in
          let initial = F.union (ids finalUser) (ids catalog) in
          let reachable = close initial initial in
          List.filter
            (fun (func : LIR.functionDef) -> F.mem func.LIR.id reachable)
            allUser
      in
      if plan.P.emitFunctionEvents && plan.P.verbosity >= 3 then (
        Output.println
          ("  [COMBINED] fresh: "
          ^ string_of_int (List.length allocatedUser)
          ^ ", total: "
          ^ string_of_int (List.length allUser));
        List.iter
          (fun (func : LIR.functionDef) ->
            Output.println ("    - " ^ func.LIR.name))
          allUser;
        Output.println
          ("  [TreeShaking] user funcs: "
          ^ string_of_int (List.length finalUser)));
      (* Filter stdlib functions to only include reachable ones (dead code elimination). *)
      let stdlib =
        if plan.P.options.O.disableFunctionTreeShaking then
          plan.P.stdlib.X.allocatedFunctions
        else
          let before = elapsed () in
          let funcs = reachableStdlib plan.P.stdlib callGraph finalUser in
          record "Function Tree Shaking" (elapsed () -. before);
          funcs
      in
      (* Keep executable layout independent of the numeric ID order. *)
      let byName =
        List.stable_sort
          (fun (left : LIR.functionDef) (right : LIR.functionDef) ->
            StringOrder.compare left.LIR.name right.LIR.name)
      in
      (* A caller-optimized instance retains its library ABI. Emit just that
         body when it survived optimization and tree shaking. *)
      let stdlib =
        let specialized =
          List.fold_left
            (fun ids (func : LIR.functionDef) ->
              if
                FunctionIdMap.containsKey func.LIR.id
                  plan.P.stdlib.X.specializationBodies
                || Text.startsWith func.LIR.name "__dark_eq_"
                || Text.startsWith func.LIR.name "__dark_compare_"
              then F.add func.LIR.id ids
              else ids)
            F.empty finalUser
        in
        List.filter
          (fun (func : LIR.functionDef) -> not (F.mem func.LIR.id specialized))
          stdlib
        |> byName
      in
      let finalUser = byName finalUser in
      let deduplicate functions =
        let prebuilt = X.addFunctionNames S.empty stdlib in
        let _, retained =
          List.fold_left
            (fun (names, all) (func : LIR.functionDef) ->
              match M.find_opt func.LIR.name names with
              | None -> (M.add func.LIR.name func names, func :: all)
              | Some existing when C.lirFunctionEquals existing func ->
                  (names, all)
              | Some _
                when Text.startsWith func.LIR.name "__dark_eq_"
                     || Text.startsWith func.LIR.name "__dark_compare_"
                     || Text.startsWith func.LIR.name "Darklang.Stdlib."
                     || S.mem func.LIR.name prebuilt ->
                  (names, all)
              | Some _ ->
                  Crash.crash
                    ("Conflicting allocated LIR functions named '"
                   ^ func.LIR.name ^ "'"))
            (M.empty, []) functions
        in
        List.rev retained
      in
      (* x64 additionally requires a single symbol for overlapping source
         declarations, e.g. a package also carried by the library. *)
      let all =
        match plan.P.baseContext.X.target with
        | Platform.LinuxX86_64 | Platform.MacOSX86_64 -> deduplicate (stdlib @ finalUser)
        | Platform.ARM64Backend _ -> stdlib @ finalUser
      in
      let variants =
        M.map
          (fun (info : Types.sumTypeInfo) ->
            {
              LIR.typeParams = info.Types.typeParams;
              variants =
                List.map
                  (fun (variant : Types.sumVariantInfo) ->
                    {
                      LIR.name = variant.Types.name;
                      tag = variant.Types.tag;
                      payload =
                        (match variant.Types.fields with
                        | [] -> None
                        | [ field ] -> Some field
                        | fields -> Some (AST.TTuple fields));
                      fieldCount = List.length variant.Types.fields;
                    })
                  info.Types.variants;
            })
          env.Types.indexedSumTypeReg
      in
      let allocatedProgram =
        LIR.Program
          (all, variants, registry.R.releaseTypes.MemoryPlanning.recordFields)
      in
      let writes =
        match plan.P.baseContext.X.target with
        | Platform.LinuxX86_64 | Platform.MacOSX86_64 -> FunctionIdMap.empty
        | Platform.ARM64Backend _ ->
            let merged = merge through summaries in
            List.fold_left
              (fun writes changes -> X.overlayWrites writes merged changes)
              plan.P.stdlib.X.arm64Writes
              [
                plan.P.prebuiltCallGraphSummaries;
                dependencySummaries;
                summaries;
              ]
      in
      if
        PipelineDiagnostics.shouldDumpIR plan.P.verbosity
          plan.P.options.O.dumpLIR
      then
        PipelineDiagnostics.printLIRProgram plan.P.options
          "=== LIR (After Register Allocation) ===" allocatedProgram;
      Option.iter (fun report -> CompilationWork.linked report all) work;
      let* binary =
        BinaryOutput.generateBinary ~libraries:plan.P.stdlib.X.nativeLibraries
          ?work plan.P.baseContext.X.target plan.P.verbosity plan.P.options
          elapsed plan.P.passTimingRecorder "  [backend.codegen] Code Generation..."
          "  [backend.emit] ARM64 Emit ({format})..." false false
          plan.P.codegenProfile registry.R.releaseTypes writes allocatedProgram
      in
      Ok (plan.P.stdlib, binary)
    with
    | Failure message | Invalid_argument message ->
        Error ("Compilation failed: " ^ message)
    | ex -> Error ("Compilation failed: " ^ Printexc.to_string ex)
  in
  let duration = elapsed () in
  (match result with
  | Ok _ ->
      log plan.P.verbosity 1
        ("  ✓ Compilation complete ("
        ^ FloatFormat.roundTrip (roundOne duration)
        ^ "ms)")
  | Error _ -> ());
  let library, result =
    match result with
    | Ok (library, binary) -> (library, Ok binary)
    | Error error -> (plan.P.stdlib, Error error)
  in
  ( library,
    {
      O.target = plan.P.baseContext.X.target;
      result;
      compileTime = Int64.of_float (duration *. 1e6);
    } )
