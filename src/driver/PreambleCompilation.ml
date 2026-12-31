(* PreambleCompilation.ml - Compile reusable preamble contexts and their dependencies. *)
module X = CompilationContexts
module P = SourcePreparation
module M = StringOrder.Map
module S = StringOrder.Set

let ( let* ) = Result.bind

let preambleError error =
  let prefix = "Reference count insertion error: " in
  if Text.startsWith error prefix then
    "Preamble RC insertion error: "
    ^ String.sub error (String.length prefix)
        (String.length error - String.length prefix)
  else "Preamble " ^ error

(* The checked AST already contains the results of type checking. Build the
   merged lookup tables only while compiling this file, so planning the
   suite does not keep a copy of every file's resolution tables alive. *)
let loweringEnvironment (stdlib : X.stdlibResult) (analysis : X.preambleAnalysis) =
  Types.mergeTypeCheckEnv stdlib.X.context.X.typeCheckEnv
    (WrittenChecking.typeCheckEnvironment analysis.X.typedAST)

(* Build preamble with stdlib as base, returning extended context for test compilation.
   Preamble functions go through the full pipeline (parse → typecheck → mono → inline → lift → ANF → RC → TCO).
   The result is built once per file and reused for all tests in that file. *)
let buildCheckedContext (stdlib : X.stdlibResult)
    (analysis : X.preambleAnalysis) recorder =
  let typed = analysis.X.typedAST in
  let env = loweringEnvironment stdlib analysis in
  let generic = analysis.X.genericFuncDefs in
  (* Merge stdlib generics with preamble generics. *)
  let merged = M.fold M.add generic stdlib.X.context.X.genericFuncDefs in
  (* Convert preamble to ANF (mono → inline → lift → ANF). *)
  let* conversion =
    P.convertTypedDeclarationsWithTrace recorder (Some stdlib.X.context)
      (P.Monomorphize (Some stdlib.X.context.X.genericFuncDefs)) env typed
    |> Result.map_error (fun error -> "Preamble SSA lowering error: " ^ error)
  in
  let registries = conversion.P.registries in
  let options = CompilerOptions.defaultOptions in
  let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
  let elapsed () =
    (Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start
  in
  let returns =
    X.mergeReturnTypes stdlib.X.context.X.returnTypes
      conversion.P.localReturnTypes
  in
  let names =
    List.fold_left
      (fun names (func : SSAANF.functionDef) -> S.add func.SSAANF.name names)
      stdlib.X.context.X.baseFuncNames conversion.P.functions
  in
  let values =
    M.fold M.add
      (X.checkedValueArtifacts typed)
      stdlib.X.context.X.checkedValues
  in
  let context =
    X.buildContext
      ~parent:
        (stdlib.X.context, conversion.P.localReturnTypes, conversion.P.functions)
      stdlib.X.context.X.target conversion.P.symbols env values merged
      conversion.P.specRegistry registries names returns
  in
  let context =
    {
      context with
      X.writtenEnvironment =
        Some
          (WrittenChecking.includeAllocatedFunctions conversion.P.symbols
             analysis.X.writtenEnvironment);
    }
  in
  let* functions, ssa, typeMap, (), (workers, contracts) =
    SSAPipeline.buildSSA
      ~summarizeInitial:(fun _ -> ())
      0 options elapsed registries
      InliningCommon.defaultConfig FunctionIdMap.empty M.empty
      SpecializationIdentity.FunctionSet.empty conversion.P.functions
      FunctionIdMap.empty false recorder
    |> Result.map_error preambleError
  in
  let context = X.includeCompiledFunctions (functions @ workers) context in
  let* allocated, summaries =
    NativePipeline.lowerToAllocatedLirWithKnown ~contracts
      stdlib.X.callGraphSummaries stdlib.X.context.X.target 0 options elapsed
      recorder "preamble" ssa typeMap registries None returns
    |> Result.map_error (fun error -> "Preamble " ^ error)
  in
  Option.iter
    (fun work ->
      let producer = CompilationWork.start work CompilationWork.Package in
      CompilationWork.ssa producer conversion.P.functions;
      CompilationWork.allocated producer allocated)
    stdlib.X.work;
  let stdlibNames = stdlib.X.allocatedNames in
  let symbolic =
    List.filter
      (fun (func : LIR.functionDef) -> not (S.mem func.LIR.name stdlibNames))
      allocated
  in
  (* Merge TypeMaps (stdlib + preamble). *)
  let typeMap = ANF.TypeMap.merge stdlib.X.stdlibTypeMap typeMap in
  Ok
    ( stdlib,
      {
        X.context;
        typeMap;
        symbolicFunctions = symbolic;
        symbolicNames = X.addFunctionNames S.empty symbolic;
        callGraphSummaries = summaries;
        symbolicCallGraph =
          DeadCodeElimination.buildCallGraph
            (CheckedAST.functionIds context.X.symbols)
            symbolic;
      } )

(* Compile original, independently parsed package units without an entry expression. *)
let buildPackageContext stdlib sources =
  let* analysis = PreambleAnalysis.analyzeSources true stdlib sources in
  buildCheckedContext stdlib analysis None

(* Build preamble context from a typed preamble analysis and precomputed specializations. *)
let buildPreambleContextFromAnalysis ~sourceFile (stdlib : X.stdlibResult)
    (analysis : X.preambleAnalysis)
    (specialization : SpecializationIdentity.specializationResult) recorder =
  let env = loweringEnvironment stdlib analysis in
  let specs =
    P.mergeSpecRegistries stdlib.X.context.X.specRegistry
      specialization.SpecializationIdentity.specRegistry
  in
  let generic =
    M.fold M.add analysis.X.genericFuncDefs stdlib.X.context.X.genericFuncDefs
  in
  let _, items = CheckedAST.viewProgram analysis.X.typedAST in
  let symbols, functions =
    SpecializationIdentity.importSpecializedFunctions
      specialization.SpecializationIdentity.symbols
      specialization.SpecializationIdentity.specializedFuncs
  in
  let tops =
    List.map (fun func -> CheckedAST.FunctionDef func) functions @ items
  in
  let* () =
    DictionaryFunctionKeys.check stdlib.X.context.X.keyFunctions symbols
      env.Types.aliasReg
      env.Types.indexedTypeReg
      env.Types.indexedSumTypeReg tops
  in
  let symbols, tops =
    CheckedMaterializeHelpers.materializeEqHelpersInTopLevelsWithIndexedSums
      ~isCompiled:(fun name -> S.mem name stdlib.X.context.X.baseFuncNames)
      symbols env.Types.aliasReg
      env.Types.indexedTypeReg
      env.Types.variantLookup
      env.Types.indexedSumTypeReg tops
  in
  let program = CheckedAST.programFromCheckedParts (symbols, tops) in
  let* conversion =
    P.convertTypedDeclarationsWithTrace recorder (Some stdlib.X.context)
      (P.ReplaceTypeApps specs) env program
  in
  let registries = conversion.P.registries in
  let options = CompilerOptions.defaultOptions in
  let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
  let elapsed () =
    (Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start
  in
  let returns =
    X.mergeReturnTypes stdlib.X.context.X.returnTypes
      conversion.P.localReturnTypes
  in
  let names =
    List.fold_left
      (fun names (func : SSAANF.functionDef) -> S.add func.SSAANF.name names)
      stdlib.X.context.X.baseFuncNames conversion.P.functions
  in
  let values =
    M.fold M.add
      (X.checkedValueArtifacts analysis.X.typedAST)
      stdlib.X.context.X.checkedValues
  in
  let context =
    X.buildContext
      ~parent:
        (stdlib.X.context, conversion.P.localReturnTypes, conversion.P.functions)
      stdlib.X.context.X.target conversion.P.symbols env
      values generic conversion.P.specRegistry registries names returns
  in
  let context =
    {
      context with
      X.keyFunctions =
        List.fold_left
          (fun functions -> function
            | CheckedAST.FunctionDef fn
              when not
                     (String.starts_with ~prefix:"Darklang.Stdlib."
                        fn.CheckedAST.name) ->
                FunctionIdMap.add fn.CheckedAST.id fn functions
            | CheckedAST.FunctionDef _ | CheckedAST.TypeDef _
            | CheckedAST.Expression _ | CheckedAST.ValueDef _ ->
                functions)
          stdlib.X.context.X.keyFunctions items;
      X.writtenEnvironment =
        Some
          (WrittenChecking.includeAllocatedFunctions conversion.P.symbols
             analysis.X.writtenEnvironment);
    }
  in
  let* functions, ssa, typeMap, (), (workers, contracts) =
    SSAPipeline.buildSSA
      ~summarizeInitial:(fun _ -> ())
      0 options elapsed registries
      InliningCommon.defaultConfig FunctionIdMap.empty M.empty
      SpecializationIdentity.FunctionSet.empty conversion.P.functions
      FunctionIdMap.empty false recorder
    |> Result.map_error preambleError
  in
  let context = X.includeCompiledFunctions (functions @ workers) context in
  let* allocated, summaries =
    NativePipeline.lowerToAllocatedLirWithKnown ~contracts
      stdlib.X.callGraphSummaries stdlib.X.context.X.target 0 options elapsed
      recorder "preamble" ssa typeMap registries None returns
    |> Result.map_error (fun error -> "Preamble " ^ error)
  in
  Option.iter
    (fun work ->
      let producer =
        CompilationWork.start work (CompilationWork.Preamble sourceFile)
      in
      CompilationWork.ssa producer conversion.P.functions;
      CompilationWork.allocated producer allocated)
    stdlib.X.work;
  let stdlibNames = stdlib.X.allocatedNames in
  let symbolic =
    List.filter
      (fun (func : LIR.functionDef) -> not (S.mem func.LIR.name stdlibNames))
      allocated
  in
  let typeMap = ANF.TypeMap.merge stdlib.X.stdlibTypeMap typeMap in
  Ok
    ( stdlib,
      {
        X.context;
        typeMap;
        symbolicFunctions = symbolic;
        symbolicNames = X.addFunctionNames S.empty symbolic;
        callGraphSummaries = summaries;
        symbolicCallGraph =
          DeadCodeElimination.buildCallGraph
            (CheckedAST.functionIds context.X.symbols)
            symbolic;
      } )
