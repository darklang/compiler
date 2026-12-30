(* StdlibCompilation.ml - Build reusable standard-library functions and concrete specializations. *)
[@@@warning "-4"]

module U = UpstreamSelection
module X = CompilationContexts
module P = SourcePreparation
module M = StringOrder.Map
module S = StringOrder.Set
module K = SpecializationIdentity.SpecMap
module F = SpecializationIdentity.FunctionSet
module Specs = SpecializationIdentity.SpecSet

let ( let* ) = Result.bind

(* Parse embedded sources, each with its per-item compiler annotations. *)
let parseEmbedded files =
  let* reasons =
    CompilerAnnotations.parseReasons EmbeddedStdlib.compilerReasons
  in
  let load (filename, text) =
    SourceInventory.parse
      ~reasons
      (ContentEncoding.decodeContent None text)
    |> Result.map_error (fun error ->
        "Error parsing " ^ filename ^ ": " ^ error)
    |> Result.map (fun source -> (filename, source))
  in
  ResultList.traverse load files

type kind = Compiler | Tests

let upstreamSources = function
  | Tests -> EmbeddedStdlib.upstreamSources
  | Compiler ->
      List.filter
        (fun (path, _) -> not (U.isTestFile path))
        EmbeddedStdlib.upstreamSources

let parse upstream () = parseEmbedded (upstream @ EmbeddedStdlib.sources)

let select upstream sources =
  let* graph = UpstreamGraph.decode EmbeddedStdlib.upstreamGraph in
  U.check ~graph ~roots:(List.map fst upstream)
    ~supplements:(List.map fst EmbeddedStdlib.sources) sources |> Result.map fst

(* Only double-underscore names declared upstream are public in user code. *)
let darkInternals sources =
  let upstream = S.of_list (List.map fst EmbeddedStdlib.upstreamSources) in
  sources
  |> List.filter (fun (path, _) -> S.mem path upstream)
  |> List.concat_map (fun (path, source) -> SourceSelection.nodes path source)
  |> List.map (fun (node : SourceSelection.node) -> node.SourceSelection.name)
  |> List.filter (fun name ->
      List.exists
        (String.starts_with ~prefix:"__")
        (String.split_on_char '.' name))
  |> S.of_list

let definitionNames program =
  CheckedAST.programTopLevels program
  |> List.filter_map (function
    | CheckedAST.FunctionDef fn -> Some fn.CheckedAST.name
    | CheckedAST.ValueDef value -> Some value.CheckedAST.name
    | CheckedAST.TypeDef _ | CheckedAST.Expression _ -> None)

let selectedNames () =
  let upstream = upstreamSources Compiler in
  let* sources = parse upstream () in
  let* selected = select upstream sources in
  Ok (definitionNames selected.U.program)

let launchFacts functions =
  let readers =
    List.fold_left
      (fun readers (func : SSAANF.functionDef) ->
        if SSACallGraph.readsExecutableState func then
          F.add func.SSAANF.id readers
        else readers)
      F.empty functions
  in
  let launchInitializer =
    List.find_map
      (fun (func : SSAANF.functionDef) ->
        if func.SSAANF.name = "Builtin.__initializeExecutablePath" then
          Some
            {
              X.id = func.SSAANF.id;
              parameterTypes =
                List.map
                  (fun (param : ANF.typedParam) -> param.ANF.typ)
                  func.SSAANF.typedParams;
              returnType = func.SSAANF.returnType;
            }
        else None)
      functions
  in
  (readers, launchInitializer)

(* Selection, checking and optimization are target independent. Prepare them
   eagerly so a multi-target build can supply the same SSA to each backend. *)
let measure progress recorder stage name operation =
  progress stage;
  let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
  let result = operation () in
  PipelineDiagnostics.recordPassTiming recorder name
    ((Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start);
  result

let prepareChecked ~progress kind recorder darkInternals
    { U.program = checked; environment = written; testHelpers } =
  let testParts = kind = Tests in
  let env = WrittenChecking.typeCheckEnvironment checked in
  let symbols, tops = CheckedAST.viewProgram checked in
  let symbols, tops =
    CheckedMaterializeHelpers.materializeEqHelpersInTopLevelsWithIndexedSums
      symbols env.Types.aliasReg env.Types.indexedTypeReg
      env.Types.variantLookup env.Types.indexedSumTypeReg tops
  in
  let typed = CheckedAST.programFromCheckedParts (symbols, tops) in
  (* Extract generic function definitions for on-demand monomorphization. *)
  let generic = SpecializationIdentity.extractGenericFuncDefs typed in
  let* conversion =
    measure progress recorder "convert" "Stdlib detail: Declaration conversion"
      (fun () ->
        P.convertTypedDeclarationsWithTrace recorder None (P.Monomorphize None)
          env typed)
  in
  let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
  let elapsed () =
    (Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start
  in
  let registries = conversion.P.registries in
  let returns = P.extractReturnTypes registries.AST_to_SSA.funcReg in
  let names = X.buildBaseFuncNames registries in
  let symbols = conversion.P.symbols in
  let values = X.checkedValueArtifacts typed in
  let writtenEnvironment =
    Some
      (WrittenChecking.includeAllocatedFunctions symbols written
      |> WrittenChecking.declareDarkInternals darkInternals)
  in
  let options = CompilerOptions.defaultOptions in
  progress "optimize";
  let* functions, ssa, typeMap, ssaGraph, (workers, contracts) =
    SSAPipeline.buildSSA ~summarizeInitial:SSACallGraph.build 0 options elapsed
      registries SSAPipeline.stdlibInliningConfig FunctionIdMap.empty M.empty
      F.empty conversion.P.functions FunctionIdMap.empty false recorder
  in
  let ssaMap =
    List.map
      (fun (func : SSAANF.functionDef) -> (func.SSAANF.name, func))
      conversion.P.functions
    |> M.of_list
  in
  let ids =
    List.map
      (fun (func : SSAANF.functionDef) -> (func.SSAANF.name, func.SSAANF.id))
      functions
    |> M.of_list
  in
  let launch, launchInit = launchFacts ssa in
  let ssaMap = if testParts then ssaMap else M.empty in
  let definitionNames = definitionNames typed in
  let typed =
    if testParts then typed
    else CheckedAST.programFromCheckedParts (CheckedAST.emptySymbols (), [])
  in
  let inline =
    SSAInlining.externalCandidates InliningCommon.defaultConfig functions
  in
  let lower target =
    let context =
      X.buildContext target symbols env values generic K.empty registries names
        returns
      |> X.includeCompiledFunctions (functions @ workers)
    in
    let context = { context with X.writtenEnvironment } in
    progress "lower";
    let* allocated, summaries =
      NativePipeline.lowerToAllocatedLirWithKnown ~contracts FunctionIdMap.empty
        target 0 options elapsed recorder "stdlib" ssa typeMap registries None
        returns
    in
    let callGraph =
      DeadCodeElimination.buildCallGraph
        (List.map
           (fun (func : LIR.functionDef) -> (func.LIR.name, func.LIR.id))
           allocated
        |> M.of_list)
        allocated
    in
    Ok
      {
        X.typedAST = typed;
        context;
        allocatedFunctions = allocated;
        work = None;
        nativeLibraries = [];
        allocatedNames = X.addFunctionNames S.empty allocated;
        arm64Writes = X.overlayWrites FunctionIdMap.empty summaries summaries;
        callGraphSummaries = summaries;
        stdlibCallGraph = callGraph;
        stdlibSsaFunctions = ssaMap;
        stdlibFunctionIds = ids;
        stdlibDefinitionNames = definitionNames;
        stdlibTestHelpers = testHelpers;
        stdlibLaunchState = launch;
        stdlibLaunchInitializer = launchInit;
        stdlibInlineCandidates = inline;
        stdlibSsaCallGraph = ssaGraph;
        stdlibTypeMap = (if testParts then typeMap else ANF.TypeMap.empty);
      }
  in
  Ok lower

let buildCheckedStdlib ~recorder target checked =
  let* lower =
    prepareChecked ~progress:ignore Compiler (Some recorder) S.empty checked
  in
  lower target

let prepareStdlib ?(progress = ignore) kind recorder =
  let upstream = upstreamSources kind in
  let* sources =
    measure progress recorder "parse"
      "Stdlib detail: Source loading and parsing" (parse upstream)
  in
  let* selection =
    measure progress recorder "type-check"
      "Stdlib detail: Selection and type checking" (fun () ->
        select upstream sources)
  in
  prepareChecked ~progress kind recorder (darkInternals sources) selection

(* This view shares all compiled bodies and their layouts. Only lookup and
   trait dispatch differ between local and imported tests. *)
let forLocalTests (library : X.stdlibResult) =
  let context = library.X.context in
  match context.X.writtenEnvironment with
  | None -> Crash.crash "Missing standard library environment"
  | Some environment ->
      let* local, traits =
        WrittenChecking.withoutDeclarations library.X.stdlibTestHelpers environment
      in
      let context =
        { context with X.writtenEnvironment = Some local;
                       symbols = CheckedAST.withTraitCatalog traits context.X.symbols }
      in
      Ok { library with X.context }

(* Build stdlib specializations for a spec set and merge them into the stdlib result. *)
let buildStdlibSpecializations (stdlib : X.stdlibResult) specs externalTypes
    externalVariants externalSymbols recorder =
  if Specs.is_empty specs then Ok stdlib
  else
    let base = stdlib.X.context in
    let env = base.X.typeCheckEnv in
    let variants = M.fold M.add externalVariants env.Types.variantLookup in
    let indexed =
      Types.indexTypeRegistry variants
        (TypeRegistries.recordTypeParamsRegistry externalTypes)
        (TypeRegistries.recordFieldsRegistry externalTypes)
    in
    let types = M.fold M.add indexed env.Types.indexedTypeReg in
    let symbols =
      CheckedAST.includeTypeMetadata externalSymbols base.X.symbols
    in
    let symbols =
      M.fold
        (fun name (info : Types.sumTypeInfo) symbols ->
          List.fold_left
            (fun symbols (variant : Types.sumVariantInfo) ->
              snd
                (CheckedAST.internConstructor name variant.Types.name
                   variant.Types.tag symbols))
            symbols info.Types.variants)
        (Types.indexSumTypeRegistry variants)
        symbols
    in
    let* specialization =
      Monomorphization.specializeFromSpecs symbols base.X.genericFuncDefs specs
    in
    let initialSpecs =
      P.mergeSpecRegistries base.X.specRegistry
        specialization.SpecializationIdentity.specRegistry
    in
    let existing name = M.mem name stdlib.X.stdlibFunctionIds in
    let newFunctions =
      List.filter
        (fun (artifact : SpecializationIdentity.genericFunctionArtifact) ->
          not (existing artifact.SpecializationIdentity.func.CheckedAST.name))
        specialization.SpecializationIdentity.specializedFuncs
    in
    if newFunctions = [] then
      Ok { stdlib with X.context = { base with X.specRegistry = initialSpecs } }
    else
      let* typeDefs, _ = AST_to_SSA.splitDeclarations stdlib.X.typedAST in
      let symbols, functions =
        SpecializationIdentity.importSpecializedFunctions
          specialization.SpecializationIdentity.symbols newFunctions
      in
      let symbols, initialTops =
        List.fold_left
          (fun (symbols, all) func ->
            let symbols, tops =
              CheckedMaterializeHelpers.materializeEqHelpersInTopLevels symbols
                env.Types.aliasReg types variants
                [ CheckedAST.FunctionDef func ]
            in
            (symbols, tops :: all))
          (symbols, []) functions
      in
      let initialFunctions =
        List.rev initialTops |> List.concat
        |> List.filter_map (function
          | CheckedAST.FunctionDef func -> Some func
          | _ -> None)
      in
      let helperSpecs =
        List.map
          (Monomorphization.collectTypeAppsFromFunc symbols)
          initialFunctions
        |> List.fold_left Specs.union Specs.empty
        |> Specs.filter (fun (name, _) -> M.mem name base.X.genericFuncDefs)
      in
      let* helper =
        Monomorphization.specializeFromSpecs symbols base.X.genericFuncDefs
          helperSpecs
      in
      let combined =
        P.mergeSpecRegistries initialSpecs
          helper.SpecializationIdentity.specRegistry
      in
      let symbols, helpers =
        SpecializationIdentity.importSpecializedFunctions
          helper.SpecializationIdentity.symbols
          helper.SpecializationIdentity.specializedFuncs
      in
      let tops =
        helpers @ initialFunctions
        |> List.filter (fun (func : CheckedAST.functionDef) ->
            not (existing func.CheckedAST.name))
        |> List.map (fun func -> CheckedAST.FunctionDef func)
      in
      let symbols, tops =
        CheckedMaterializeHelpers.materializeEqHelpersInTopLevels symbols
          env.Types.aliasReg types variants tops
      in
      let _, materialized =
        List.fold_left
          (fun (seen, all) top ->
            match top with
            | CheckedAST.FunctionDef func
              when not (S.mem func.CheckedAST.name seen) ->
                (S.add func.CheckedAST.name seen, func :: all)
            | _ -> (seen, all))
          (S.empty, []) tops
      in
      let materialized = List.rev materialized in
      let symbols, checkedDefs =
        List.fold_left
          (fun (symbols, defs) typeDef ->
            let name =
              match typeDef with
              | AST.RecordDef (name, _, _)
              | AST.SumTypeDef (name, _, _)
              | AST.TypeAlias (name, _, _) ->
                  name
            in
            let id, symbols = CheckedAST.internType name symbols in
            ( symbols,
              CheckedAST.TypeDef (id, CheckedAST.checkedTypeDef typeDef) :: defs
            ))
          (symbols, []) typeDefs
      in
      let program =
        CheckedAST.programFromCheckedParts
          ( symbols,
            List.rev checkedDefs
            @ List.map (fun func -> CheckedAST.FunctionDef func) materialized )
      in
      let renderingEnv =
        {
          env with
          Types.indexedTypeReg = types;
          indexedSumTypeReg = Types.indexSumTypeRegistry variants;
          variantLookup = variants;
        }
      in
      let* program =
        P.prepareDiagnosticRenderers renderingEnv base.X.genericFuncDefs
          existing combined program
      in
      let* prepared =
        P.prepareProgramForSSA (P.ReplaceTypeApps combined)
          base.X.lambdaLiftTypeReg base.X.lambdaLiftVariantLookup
          base.X.baseFuncNames base.X.lambdaLiftFunctions base.X.checkedValues
          recorder program
      in
      let* typeDefs, functions = AST_to_SSA.splitDeclarations prepared in
      let symbols = CheckedAST.programSymbols prepared in
      let registries, local, functions =
        P.buildRegistriesForProgram recorder (Some base.X.symbols) symbols true
          base.X.registries.AST_to_SSA.moduleRegistry base.X.registries typeDefs
          functions
      in
      let registries =
        {
          registries with
          AST_to_SSA.typeReg =
            M.fold M.add externalTypes registries.AST_to_SSA.typeReg;
          recordFieldsReg =
            M.fold M.add
              (TypeRegistries.recordFieldsRegistry externalTypes)
              registries.AST_to_SSA.recordFieldsReg;
          recordTypeParamsReg =
            M.fold M.add
              (TypeRegistries.recordTypeParamsRegistry externalTypes)
              registries.AST_to_SSA.recordTypeParamsReg;
          variantLookup =
            M.fold M.add externalVariants registries.AST_to_SSA.variantLookup;
          sumMetadata =
            LoweringPrimitives.mergeSumMetadata
              registries.AST_to_SSA.sumMetadata
              (LoweringPrimitives.sumMetadataFromVariantLookup externalVariants);
          rcSumShapeReg =
            M.fold M.add
              (TypeRegistries.rcSumShapeRegistryFromVariantLookup
                 externalVariants)
              registries.AST_to_SSA.rcSumShapeReg;
        }
      in
      let localReturns = P.extractReturnTypes local.AST_to_SSA.funcReg in
      let* preparedSSA, _ =
        AST_to_SSA.convertFunctions symbols registries (ANF.VarGen 0) functions
      in
      let options = CompilerOptions.defaultOptions in
      let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
      let elapsed () =
        (Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start
      in
      let* optimized, ssa, typeMap, ssaGraph, (workers, contracts) =
        SSAPipeline.buildSSA ~summarizeInitial:SSACallGraph.build 0 options
          elapsed registries SSAPipeline.stdlibInliningConfig
          FunctionIdMap.empty M.empty F.empty preparedSSA FunctionIdMap.empty false
          recorder
      in
      let newMap =
        List.map
          (fun (func : SSAANF.functionDef) -> (func.SSAANF.name, func))
          optimized
        |> M.of_list
      in
      let returns = X.mergeReturnTypes base.X.returnTypes localReturns in
      let* allocated, summaries =
        NativePipeline.lowerToAllocatedLirWithKnown ~contracts
          stdlib.X.callGraphSummaries base.X.target 0 options elapsed recorder
          "stdlib_specializations" ssa typeMap registries None returns
      in
      Option.iter
        (fun work ->
          CompilationWork.ssa work "specialization" preparedSSA;
          CompilationWork.allocated work "specialization" allocated)
        stdlib.X.work;
      let allLir = stdlib.X.allocatedFunctions @ allocated in
      let typeMap = ANF.TypeMap.merge stdlib.X.stdlibTypeMap typeMap in
      let ssaMap = M.fold M.add newMap stdlib.X.stdlibSsaFunctions in
      let newIds =
        List.map (fun (func : SSAANF.functionDef) -> (func.SSAANF.name, func.SSAANF.id)) optimized
        |> M.of_list
      in
      let newLaunch, newInitializer = launchFacts ssa in
      let newInline =
        SSAInlining.externalCandidates InliningCommon.defaultConfig optimized
      in
      let inline =
        FunctionIdMap.fold
          (fun values id info -> FunctionIdMap.add id info values)
          stdlib.X.stdlibInlineCandidates newInline
      in
      let callGraph =
        let added =
          DeadCodeElimination.buildCallGraph registries.AST_to_SSA.functionIds
            allocated
        in
        FunctionIdMap.merge stdlib.X.stdlibCallGraph added
      in
      let names =
        List.fold_left
          (fun names (func : SSAANF.functionDef) -> S.add func.SSAANF.name names)
          base.X.baseFuncNames optimized
      in
      let lambdaTypes, lambdaVariants =
        LiftFunctions.prepareLambdaLiftBaseTypes registries.AST_to_SSA.typeReg
          registries.AST_to_SSA.variantLookup
      in
      let context =
        {
          base with
          X.symbols;
          writtenEnvironment =
            Option.map
              (WrittenChecking.includeAllocatedFunctions symbols)
              base.X.writtenEnvironment;
          specRegistry = combined;
          registries;
          baseFuncNames = names;
          lambdaLiftFunctions =
            X.extendLiftFunctions base registries localReturns optimized;
          lambdaLiftTypeReg = lambdaTypes;
          lambdaLiftVariantLookup = lambdaVariants;
          returnTypes = returns;
        }
        |> X.includeCompiledFunctions (optimized @ workers)
      in
      let callGraphSummaries =
        FunctionSummary.mergeFunctionSummaries stdlib.X.callGraphSummaries
          summaries
      in
      Ok
        {
          stdlib with
          X.context;
          allocatedFunctions = allLir;
          allocatedNames = X.addFunctionNames stdlib.X.allocatedNames allocated;
          arm64Writes =
            X.overlayWrites stdlib.X.arm64Writes callGraphSummaries summaries;
          callGraphSummaries;
          stdlibCallGraph = callGraph;
          stdlibSsaFunctions = ssaMap;
          stdlibFunctionIds = M.fold M.add newIds stdlib.X.stdlibFunctionIds;
          stdlibLaunchState = F.union newLaunch stdlib.X.stdlibLaunchState;
          stdlibLaunchInitializer =
            (match newInitializer with
            | Some _ -> newInitializer
            | None -> stdlib.X.stdlibLaunchInitializer);
          stdlibInlineCandidates = inline;
          stdlibSsaCallGraph =
            FunctionIdMap.merge stdlib.X.stdlibSsaCallGraph ssaGraph;
          stdlibTypeMap = typeMap;
        }
