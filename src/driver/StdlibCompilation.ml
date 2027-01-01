(* StdlibCompilation.ml - Build reusable standard-library functions and concrete specializations. *)
[@@@warning "-4"]

module U = UpstreamSelection
module X = CompilationContexts
module P = SourcePreparation
module M = StringOrder.Map
module S = StringOrder.Set
module F = SpecializationIdentity.FunctionSet
module Specs = SpecializationIdentity.SpecSet

let ( let* ) = Result.bind

type kind = Compiler | Tests

let sourcesFor kind sources =
  match kind with
  | Tests -> sources
  | Compiler -> List.filter (fun (path, _) -> not (U.isTestFile path)) sources

(* Give the host the upstream parse while source ranges and tokens are
   available. Only the compiler inventory survives into selection. *)
let parse ?onUpstream upstream supplements () =
  let* reasons =
    CompilerAnnotations.parseReasons EmbeddedStdlib.compilerReasons
  in
  let load inspect (filename, text) =
    let* parsed =
      SourceInventory.parseWithTokens ~reasons
        (ContentEncoding.decodeContent None text)
      |> Result.map_error (fun error ->
          "Error parsing " ^ filename ^ ": " ^ error)
    in
    Option.iter (fun visit -> visit filename parsed) inspect;
    Ok (filename, parsed.SourceInventory.inventory)
  in
  let* sources = ResultList.traverse (load onUpstream) upstream in
  let* additions = ResultList.traverse (load None) supplements in
  Ok (sources @ additions)

let select upstream supplements sources =
  let* graph = UpstreamGraph.decode EmbeddedStdlib.upstreamGraph in
  U.check ~graph ~roots:(List.map fst upstream)
    ~supplements:(List.map fst supplements) sources |> Result.map fst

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
  let upstream = sourcesFor Compiler EmbeddedStdlib.upstreamSources in
  let supplements = sourcesFor Compiler EmbeddedStdlib.sources in
  let* sources = parse upstream supplements () in
  let* selected = select upstream supplements sources in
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
  let libraryShapes = conversion.P.libraryShapes in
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
  (* Publish only concrete instances supplied by this library. Full programs
     need their SSA before the library's conservative inlining pass. *)
  let specializations =
    SpecializationIdentity.SpecMap.filter
      (fun _ name -> M.mem name ids)
      conversion.P.specRegistry
  in
  let specializationBodies =
    SpecializationIdentity.SpecMap.fold
      (fun _ name bodies ->
        match M.find_opt name ssaMap with
        | None -> bodies
        | Some func -> FunctionIdMap.add func.SSAANF.id func bodies)
      specializations FunctionIdMap.empty
  in
  (* Keep the optimizer's dependency boundary even when the equality
     helper itself is supplied by the library instead of the local unit. *)
  let equalityDependencies =
    M.fold
      (fun name (func : SSAANF.functionDef) ids ->
        if String.starts_with ~prefix:"__dark_eq_" name then
          SSACallGraph.addReferences func ids
        else ids)
      ssaMap F.empty
  in
  let ssaMap = if testParts then ssaMap else M.empty in
  let definitionNames = definitionNames typed in
  let inline =
    SSAInlining.externalCandidates InliningCommon.defaultConfig functions
  in
  let lower target =
    let context =
      X.buildContext ~libraryShapes target symbols env values generic
        specializations registries names returns
      |> X.includeCompiledFunctions ~graph:ssaGraph (functions @ workers)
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
        X.context;
        allocatedFunctions = allocated;
        work = None;
        nativeLibraries = [];
        allocatedNames = X.addFunctionNames S.empty allocated;
        arm64Writes = X.overlayWrites FunctionIdMap.empty summaries summaries;
        callGraphSummaries = summaries;
        stdlibCallGraph = callGraph;
        specializationBodies;
        equalityDependencies;
        stdlibSsaFunctions = ssaMap;
        stdlibFunctionIds = ids;
        stdlibDefinitionNames = definitionNames;
        stdlibTestHelpers = testHelpers;
        stdlibLaunchState = launch;
        stdlibLaunchInitializer = launchInit;
        stdlibInlineCandidates = inline;
        stdlibSsaCallGraph = ssaGraph;
      }
  in
  Ok lower

let buildCheckedStdlib ~recorder target checked =
  let* lower =
    prepareChecked ~progress:ignore Compiler (Some recorder) S.empty checked
  in
  lower target

let prepareStdlib ?(progress = ignore) ?onUpstream kind recorder =
  let upstream = sourcesFor kind EmbeddedStdlib.upstreamSources in
  let supplements = sourcesFor kind EmbeddedStdlib.sources in
  let* sources =
    measure progress recorder "parse"
      "Stdlib detail: Source loading and parsing"
      (parse ?onUpstream upstream supplements)
  in
  let* selection =
    measure progress recorder "type-check"
      "Stdlib detail: Selection and type checking" (fun () ->
        select upstream supplements sources)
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

(* A specialization compiled against the library alone can serve later
   files. Never publish a caller's type metadata or trait implementations. *)
type specializationScope =
  | Library
  | Preamble of CheckedAST.program * CheckedAST.symbols

let specialize ~sourceFile (stdlib : X.stdlibResult) scope specs
    recorder =
  let available = stdlib.X.context.X.specRegistry in
  let work =
    if Specs.is_empty specs then None
    else
      Option.map
        (fun report ->
          let producer =
            CompilationWork.start report
              (CompilationWork.Specialization sourceFile)
          in
          CompilationWork.requests producer available specs;
          producer)
        stdlib.X.work
  in
  let specs =
    Specs.filter
      (fun key -> not (SpecializationIdentity.SpecMap.mem key available))
      specs
  in
  if Specs.is_empty specs then Ok stdlib
  else
    let externalTypes, externalVariants =
      match scope with
      | Library -> (M.empty, M.empty)
      | Preamble (program, _) -> (
          match AST_to_SSA.splitDeclarations program with
          | Error _ ->
              (* Preserve the declaration-only diagnostic in preamble lowering. *)
              (M.empty, M.empty)
          | Ok (declarations, functions) ->
              let aliases = AST_to_SSA.buildAliasRegistry declarations in
              let functions =
                AST_to_SSA.resolveAliasesInFunctions aliases functions
              in
              let layouts =
                AST_to_SSA.buildRegistries
                  (CheckedAST.programSymbols program)
                  M.empty declarations aliases functions
              in
              (layouts.AST_to_SSA.typeReg, layouts.AST_to_SSA.variantLookup))
    in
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
      match scope with
      | Library -> base.X.symbols
      | Preamble (_, symbols) ->
          CheckedAST.includeTypeMetadata symbols base.X.symbols
    in
    let symbols =
      if M.is_empty externalVariants then symbols
      else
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
      Monomorphization.specializeFromSpecs ~available symbols
        base.X.genericFuncDefs specs
    in
    let initialSpecs = specialization.SpecializationIdentity.specRegistry in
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
      let symbols, functions =
        SpecializationIdentity.importSpecializedFunctions
          specialization.SpecializationIdentity.symbols newFunctions
      in
      (* The base already owns its layouts, constructor tags and aliases.
         A concrete extension introduces functions only. Replaying all the
         type declarations here also forces lambda lifting to rebuild them. *)
      let program =
        CheckedAST.programFromCheckedParts
          (symbols, List.map (fun func -> CheckedAST.FunctionDef func) functions)
      in
      let renderingEnv =
        {
          env with
          Types.indexedTypeReg = types;
          indexedSumTypeReg =
            (if M.is_empty externalVariants then env.Types.indexedSumTypeReg
             else Types.indexSumTypeRegistry variants);
          variantLookup = variants;
        }
      in
      (* Close helpers and their generic calls once for the whole unit. *)
      let* program, combined =
        P.prepareDiagnosticRenderers base.X.libraryShapes renderingEnv
          base.X.genericFuncDefs existing initialSpecs program
      in
      let* prepared =
        P.prepareProgramForSSA ~available (P.ReplaceTypeApps combined)
          base.X.lambdaLiftTypeReg base.X.lambdaLiftVariantLookup
          base.X.baseFuncNames base.X.lambdaLiftFunctions base.X.checkedValues
          recorder program
      in
      let* typeDefs, functions = AST_to_SSA.splitDeclarations prepared in
      let functions =
        AST_to_SSA.resolveAliasesInFunctions env.Types.aliasReg functions
      in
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
          releaseTypes =
            MemoryPlanning.overlayReleaseTypes
              registries.AST_to_SSA.releaseTypes
              (MemoryPlanning.prepareReleaseTypes
                 (TypeRegistries.recordFieldsRegistry externalTypes)
                 (TypeRegistries.rcSumShapeRegistryFromVariantLookup
                    externalVariants));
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
          CompilationWork.ssa work preparedSSA;
          CompilationWork.allocated work allocated)
        work;
      (* Linking sorts by name. Preserve declaration order for overlapping
         names, but share the existing list for disjoint extensions. *)
      let allLir =
        if List.exists
             (fun (f : LIR.functionDef) -> S.mem f.LIR.name stdlib.X.allocatedNames)
             allocated
        then stdlib.X.allocatedFunctions @ allocated
        else allocated @ stdlib.X.allocatedFunctions
      in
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
        if M.is_empty externalTypes && M.is_empty externalVariants then
          (base.X.lambdaLiftTypeReg, base.X.lambdaLiftVariantLookup)
        else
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
        |> X.includeCompiledFunctions ~graph:ssaGraph (optimized @ workers)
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
        }

(* Only the library checker and its layouts can contribute to subsequent
   files. A checked unit may define e.g. its own Item with a different
   representation from another file's Item. Keep that extension private. *)
type preambleLibraries = { shared : X.stdlibResult; current : X.stdlibResult }

let extendForExpression ~sourceFile recorder library plan =
  P.extendForExpression
    (fun library specs -> specialize ~sourceFile library Library specs recorder)
    library plan

let buildStdlibSpecializations ~sourceFile library program plan recorder =
  let specs = plan.Monomorphization.inherited in
  if Specs.is_empty specs then Ok { shared = library; current = library }
  else
    let hasLocalTypes =
      List.exists
        (function CheckedAST.TypeDef _ -> true | _ -> false)
        (CheckedAST.programTopLevels program)
    in
    let open SpecializationIdentity in
    let scope =
      if
        hasLocalTypes
        || Specs.exists
             (fun (_, args) -> List.exists containsTypeVar args)
             specs
      then Preamble (program, plan.Monomorphization.local.symbols)
      else Library
    in
    let* current = specialize ~sourceFile library scope specs recorder in
    let shared =
      match scope with Library -> current | Preamble _ -> library
    in
    Ok { shared; current }
