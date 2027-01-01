(* CompilationContexts.ml - Define stdlib, preamble, and user-compilation interfaces. *)
[@@@warning "-30"]

module M = StringOrder.Map
module S = StringOrder.Set
module F = SpecializationIdentity.FunctionSet

let buildBaseFuncNames (registries : AST_to_SSA.registries) =
  M.fold
    (fun name _ acc -> S.add name acc)
    registries.AST_to_SSA.funcParams S.empty

(* Function equality calls the comparator stored in each closure. Save
   the same parameter signature that lambda lifting sees in a local helper. *)
let[@warning "-4"] includeComparison id name params compared =
  match params with
  | [ AST.TFunction (args, _); _ ]
    when String.starts_with ~prefix:"__dark_eq_" name
         || String.starts_with ~prefix:"__dark_key_eq_" name ->
      FunctionIdMap.add id (ClosureAnalysis.TypeListSet.singleton args) compared
  | _ -> compared

let buildLambdaLiftFunctionCatalog (registries : AST_to_SSA.registries)
    baseFuncNames returnTypes =
  let functionId name =
    match M.find_opt name registries.AST_to_SSA.functionIds with
    | Some id -> id
    | None ->
        Crash.crash
          ("Lambda-lift function '" ^ name ^ "' has no allocated identity")
  in
  let parameters, comparedParameters =
    M.fold
      (fun name args (parameters, compared) ->
        let params = List.map snd args in
        let id = functionId name in
        ( FunctionIdMap.add id params parameters,
          includeComparison id name params compared ))
      registries.AST_to_SSA.funcParams
      (FunctionIdMap.empty, FunctionIdMap.empty)
  in
  let parameters =
    M.fold
      (fun name (moduleFunc : AST.moduleFunc) current ->
        FunctionIdMap.add (functionId name) moduleFunc.AST.paramTypes current)
      registries.AST_to_SSA.moduleRegistry parameters
  in
  let parameters =
    S.fold
      (fun name current ->
        let id = functionId name in
        if FunctionIdMap.containsKey id current then current
        else FunctionIdMap.add id [] current)
      baseFuncNames parameters
  in
  let genericDefs =
    M.bindings registries.AST_to_SSA.moduleRegistry
    |> List.filter_map (fun (name, (moduleFunc : AST.moduleFunc)) ->
        if moduleFunc.AST.typeParams = [] then None
        else
          Some
            ( functionId name,
              (moduleFunc.AST.typeParams, moduleFunc.AST.returnType) ))
    |> FunctionIdMap.ofList
  in
  let returnTypes =
    M.fold
      (fun name (moduleFunc : AST.moduleFunc) current ->
        FunctionIdMap.add (functionId name) moduleFunc.AST.returnType current)
      registries.AST_to_SSA.moduleRegistry
      (FunctionIdMap.map (fun _ (_, typ) -> typ) returnTypes)
  in
  {
    LiftFunctions.comparedParameters;
    params = parameters;
    returnTypes;
    genericDefs;
  }

let mergeReturnTypes baseReturnTypes overlayReturnTypes =
  FunctionIdMap.fold
    (fun acc key value -> FunctionIdMap.add key value acc)
    baseReturnTypes overlayReturnTypes

let packageCatalogFunctionNames =
  S.of_list
    [
      "Builtin.pmFindValuesByValueType";
      "Builtin.pmGetLocationsByValue";
      "Builtin.pmEvaluateValue";
    ]

(* Generic functions whose call graph can reach a package-catalog intrinsic.
   This lets ordinary programs skip catalog specialization without changing
   the behavior of generic wrappers around the catalog API. *)
let buildPackageCatalogGenericCallers
    (genericFuncDefs : SpecializationIdentity.genericFuncDefs) =
  let callsByFunction =
    M.map
      (fun (definition : SpecializationIdentity.genericFunctionArtifact) ->
        F.elements definition.SpecializationIdentity.directDependencies
        |> List.filter_map (fun id ->
            CheckedAST.functionName id definition.SpecializationIdentity.symbols)
        |> S.of_list)
      genericFuncDefs
  in
  let rec findFixedPoint callers =
    let targets = S.union packageCatalogFunctionNames callers in
    let next =
      M.fold
        (fun name calls found ->
          if S.exists (fun called -> S.mem called targets) calls then
            S.add name found
          else found)
        callsByFunction callers
    in
    if S.cardinal next = S.cardinal callers then callers
    else findFixedPoint next
  in
  findFixedPoint S.empty

(* Shared compilation context used across pipeline steps *)
type checkedValueArtifact = {
  bindingCursor : int;
  typ : AST.semanticType;
  body : CheckedAST.expr;
}

let checkedValueArtifacts program =
  let bindingCursor =
    CheckedAST.bindingCursor (CheckedAST.programSymbols program)
  in
  M.map
    (fun (typ, body) -> { bindingCursor; typ; body })
    (CheckedAST.programValues program)

type pipelineContext = {
  symbols : CheckedAST.symbols;
  target : Platform.target;
  typeCheckEnv : Types.typeCheckEnv;
  libraryShapes : ValueRendering.shapes;
  writtenEnvironment : WrittenChecking.environment option;
  checkedValues : checkedValueArtifact M.t;
  keyFunctions : CheckedAST.functionDef FunctionIdMap.t;
  genericFuncDefs : SpecializationIdentity.genericFuncDefs;
  specRegistry : SpecializationIdentity.specRegistry;
  registries : AST_to_SSA.registries;
  baseFuncNames : S.t;
  lambdaLiftFunctions : LiftFunctions.functionCatalog;
  lambdaLiftTypeReg : TypeRegistries.typeRegistry;
  lambdaLiftVariantLookup : LiftFunctions.variantCatalog;
  projectedMirRegistries : MIR.variantRegistry * MIR.recordRegistry;
  returnTypes : (string * AST.semanticType) FunctionIdMap.t;
  packageCatalogGenericCallers : S.t;
}

(* Each new library group already has a graph from before inlining.
   Propagate comparison requirements to its callers, including recursive
   groups and callers of previously compiled functions. *)
let propagateComparisons graph compared =
  let module TS = ClosureAnalysis.TypeListSet in
  if FunctionIdMap.isEmpty compared then compared
  else
    let callers = InliningCommon.buildReverseCallGraph graph in
    FunctionIdMap.fold
      (fun result id requirements ->
        if not (FunctionIdMap.containsKey id callers) then result
        else
          let reachable =
            CallGraphReachability.findReachable callers (F.singleton id)
          in
          F.fold
            (fun caller result ->
              FunctionIdMap.change caller
                (function
                  | None -> Some requirements
                  | Some found -> Some (TS.union found requirements))
                result)
            reachable result)
      compared compared

let includeCompiledFunctions ~graph (functions : SSAANF.functionDef list)
    (context : pipelineContext) =
  let symbols =
    List.fold_left
      (fun symbols (func : SSAANF.functionDef) ->
        CheckedAST.registerGeneratedFunction func.SSAANF.name func.SSAANF.id symbols)
      context.symbols functions
  in
  let functionIds, functionNames, returnTypes, baseFuncNames =
    List.fold_left
      (fun (ids, names, returns, baseNames) (func : SSAANF.functionDef) ->
        ( M.add func.SSAANF.name func.SSAANF.id ids,
          FunctionIdMap.add func.SSAANF.id func.SSAANF.name names,
          FunctionIdMap.add func.SSAANF.id
            (func.SSAANF.name, func.SSAANF.returnType)
            returns,
          S.add func.SSAANF.name baseNames ))
      ( context.registries.AST_to_SSA.functionIds,
        context.registries.AST_to_SSA.functionNames,
        context.returnTypes,
        context.baseFuncNames )
      functions
  in
  let registries =
    {
      context.registries with
      AST_to_SSA.functionIds;
      functionNames;
      funcReg =
        SSAANF.extendRegistry functions context.registries.AST_to_SSA.funcReg;
    }
  in
  let lambdaLiftFunctions =
    (* Registries for declared signatures are unchanged here. Retain
     their parameter and generic metadata; generated names previously
     entered the base-name catalog with an empty parameter list. *)
    List.fold_left
      (fun (catalog : LiftFunctions.functionCatalog) (func : SSAANF.functionDef) ->
        let parameters =
          if FunctionIdMap.containsKey func.SSAANF.id catalog.LiftFunctions.params
          then catalog.LiftFunctions.params
          else FunctionIdMap.add func.SSAANF.id [] catalog.LiftFunctions.params
        in
        let returnType =
          match
            M.find_opt func.SSAANF.name registries.AST_to_SSA.moduleRegistry
          with
          | Some definition -> definition.AST.returnType
          | None -> func.SSAANF.returnType
        in
        {
          catalog with
          LiftFunctions.params = parameters;
          returnTypes =
            FunctionIdMap.add func.SSAANF.id returnType
              catalog.LiftFunctions.returnTypes;
        })
      context.lambdaLiftFunctions functions
  in
  let lambdaLiftFunctions =
    {
      lambdaLiftFunctions with
      LiftFunctions.comparedParameters =
        propagateComparisons graph
          lambdaLiftFunctions.LiftFunctions.comparedParameters;
    }
  in
  {
    context with
    symbols;
    typeCheckEnv =
      {
        context.typeCheckEnv with
        Types.functionCatalog = CheckedAST.functionCatalog symbols;
      };
    writtenEnvironment =
      Option.map
        (WrittenChecking.includeAllocatedFunctions symbols)
        context.writtenEnvironment;
    registries;
    baseFuncNames;
    lambdaLiftFunctions;
    returnTypes;
  }

(* Module signatures are fixed by the library. Preambles and concrete
   specializations only contribute their local declarations and generated
   functions. Preserve module precedence when a declaration shares a name. *)
let extendLiftFunctions base (registries : AST_to_SSA.registries) localReturns
    functions =
  let add id name result (catalog : LiftFunctions.functionCatalog) =
    let params, result =
      match M.find_opt name registries.AST_to_SSA.moduleRegistry with
      | Some definition -> (definition.AST.paramTypes, definition.AST.returnType)
      | None ->
          let args =
            match M.find_opt name registries.AST_to_SSA.funcParams with
            | Some parameters -> List.map snd parameters
            | None -> []
          in
          (args, result)
    in
    {
      catalog with
      LiftFunctions.comparedParameters =
        includeComparison id name params catalog.LiftFunctions.comparedParameters;
      params = FunctionIdMap.add id params catalog.LiftFunctions.params;
      returnTypes =
        FunctionIdMap.add id result catalog.LiftFunctions.returnTypes;
    }
  in
  let declared =
    FunctionIdMap.fold
      (fun catalog id (name, result) -> add id name result catalog)
      base.lambdaLiftFunctions localReturns
  in
  List.fold_left
    (fun catalog (f : SSAANF.functionDef) ->
      if FunctionIdMap.containsKey f.SSAANF.id localReturns then catalog
      else add f.SSAANF.id f.SSAANF.name f.SSAANF.returnType catalog)
    declared functions

let buildContext ?parent ~libraryShapes target symbols
    (typeCheckEnv : Types.typeCheckEnv) checkedValues genericFuncDefs specRegistry
    (registries : AST_to_SSA.registries) baseFuncNames returnTypes =
  let lambdaLiftTypeReg, lambdaLiftVariantLookup =
    LiftFunctions.prepareLambdaLiftBaseTypes registries.AST_to_SSA.typeReg
      registries.AST_to_SSA.variantLookup
  in
  {
    symbols;
    target;
    typeCheckEnv =
      {
        typeCheckEnv with
        Types.functionCatalog = CheckedAST.functionCatalog symbols;
      };
    libraryShapes;
    writtenEnvironment = None;
    checkedValues;
    keyFunctions = FunctionIdMap.empty;
    genericFuncDefs;
    specRegistry;
    registries;
    baseFuncNames;
    lambdaLiftFunctions =
      (match parent with
      | None ->
          buildLambdaLiftFunctionCatalog registries baseFuncNames returnTypes
      | Some (base, local, functions) ->
          extendLiftFunctions base registries local functions);
    lambdaLiftTypeReg;
    lambdaLiftVariantLookup;
    projectedMirRegistries =
      ( SSA_to_MIR.buildVariantRegistry registries.AST_to_SSA.variantLookup,
        SSA_to_MIR.buildRecordRegistry
          registries.AST_to_SSA.releaseTypes.MemoryPlanning.recordFields );
    returnTypes;
    packageCatalogGenericCallers =
      buildPackageCatalogGenericCallers genericFuncDefs;
  }

(* Compiled preamble context - extends stdlib for a test file
   Preamble functions are compiled ONCE per file, then reused for all tests in that file *)
(*
   Extended compilation context (stdlib + preamble)
   Type map from RC insertion (merged with stdlib's TypeMap)
   Preamble's symbolic LIR functions after register allocation
   Direct-call summary computed once with the reusable preamble unit.
*)
type preambleContext = {
  context : pipelineContext;
  symbolicFunctions : LIR.functionDef list;
  symbolicNames : StringOrder.Set.t;
  callGraphSummaries : FunctionSummary.functionSummary FunctionIdMap.t;
  symbolicCallGraph : F.t FunctionIdMap.t;
}

(* Parsed and typechecked preamble analysis for suite-level specialization *)
type preambleAnalysis = {
  typedAST : CheckedAST.program;
  writtenEnvironment : WrittenChecking.environment;
  genericFuncDefs : SpecializationIdentity.genericFuncDefs;
}

type launchInitializer = {
  id : AST.functionId;
  parameterTypes : AST.semanticType list;
  returnType : AST.semanticType;
}

(* Result of compiling stdlib - can be reused across compilations *)
(*
   Shared compilation context (typecheck env + registries)
   Pre-allocated stdlib functions (physical registers assigned, ready for merge)
   Call graph for dead code elimination (which stdlib funcs call which other funcs)
   Stdlib ANF functions indexed by name (for coverage analysis)
   Pre-reference-count bodies available to optimizations that introduce
   calls to already-monomorphized stdlib helpers.
   Pre-reference-count stdlib ANF functions available as user inlining candidates
   Call graph at SSA construction (for coverage analysis reachability)
   TypeMap from RC insertion (needed for getReachableStdlibFunctions)
*)
type stdlibResult = {
  context : pipelineContext;
  allocatedFunctions : LIR.functionDef list;
  allocatedNames : StringOrder.Set.t;
  work : CompilationWork.t option;
  nativeLibraries : Backend_Arm64_CodeGen.library list;
  arm64Writes : ARM64CalleeClobbers.writes FunctionIdMap.t;
  callGraphSummaries : FunctionSummary.functionSummary FunctionIdMap.t;
  stdlibCallGraph : F.t FunctionIdMap.t;
  equalityDependencies : SpecializationIdentity.FunctionSet.t;
  specializationBodies : SSAANF.functionDef FunctionIdMap.t;
  stdlibSsaFunctions : SSAANF.functionDef M.t;
  stdlibFunctionIds : AST.functionId M.t;
  stdlibDefinitionNames : string list;
  stdlibTestHelpers : StringOrder.Set.t;
  stdlibLaunchState : F.t;
  stdlibLaunchInitializer : launchInitializer option;
  stdlibInlineCandidates : SSAANF.functionDef FunctionIdMap.t;
  stdlibSsaCallGraph : F.t FunctionIdMap.t;
}

(* Context for compiling user code *)
type compileContext =
  | StdlibOnly of stdlibResult
  | StdlibWithPreamble of stdlibResult * preambleContext

(* Recursive custom-type identity retained only at the immutable package-value
   catalog boundary. Runtime type arguments use the same exact nested custom
   identities as ValueSearch's ValueType query. *)
type packageCustomType = {
  hash : string;
  typeArguments : packageCustomType list;
}

(* A branch-visible package location. Input order is the interpreter package
   manager's branch-prioritized order and remains observable during selection. *)
type catalogPackageLocation = {
  visibleInBranches : string list;
  owner : string;
  modules : string list;
  name : string;
}

(* Evaluation availability is explicit; missing and failed package evaluation
   both become None at the public primitive, but are distinct catalog states. *)
type packageValueEvaluatorState =
  | Available of AST.expr
  | Unavailable
  | EvaluationFailure

(* The evaluator's concrete result type is checked before its expression can
   cross into a monomorphized ValueSearch caller. *)
type typedPackageValueEvaluator = {
  resultType : AST.semanticType;
  state : packageValueEvaluatorState;
}

type packageValueCatalogEntry = {
  valueHash : string;
  runtimeType : packageCustomType;
  locations : catalogPackageLocation list;
  evaluator : typedPackageValueEvaluator;
}

(* Explicit AOT package snapshot. Unlike the interpreter package manager this
   value is immutable and contains no database or live branch traversal. *)
type packageValueCatalog =
  | PackageValueCatalog of packageValueCatalogEntry list

let emptyPackageValueCatalog = PackageValueCatalog []

(* One independently parsed source unit. Ordering is caller-owned and is
   preserved when declaration overlays are composed. *)
type sourceUnit = {
  name : string;
  purpose : NameSyntax.SourceUnitPurpose.t;
  source : string;
}

(* Request for compiling source code *)
(*
   Hosted ProgramTypes package resolver. None explicitly disables package loading.
   Optional caller-owned bounded reuse scope.
*)
type compileRequest = {
  context : compileContext;
  mode : CompilerOptions.compileMode;
  sources : sourceUnit AST.nonEmptyList;
  allowInternal : bool;
  verbosity : int;
  options : CompilerOptions.compilerOptions;
  packageValues : packageValueCatalog;
  packageManager : PackageManager.config option;
  passTimingRecorder : CompilerOptions.passTimingRecorder option;
  codegenProfile : CodegenProfile.t option;
}

let addFunctionNames =
  List.fold_left (fun names (func : LIR.functionDef) ->
      S.add func.LIR.name names)

(* A collision can invalidate an earlier write set. Read the merged summary
   for every changed identity, including those now ambiguous. *)
let overlayWrites base merged changes =
  FunctionIdMap.fold
    (fun writes id _ ->
      match FunctionIdMap.tryFind id merged with
      | None -> Crash.crash "Missing merged callee summary"
      | Some summary ->
          FunctionIdMap.change id
            (fun _ -> summary.FunctionSummary.arm64Writes)
            writes)
    base changes
