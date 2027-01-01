(* CompilationContexts.mli - Define stdlib, preamble, and user-compilation interfaces. *)
[@@@warning "-30"]

val buildBaseFuncNames : AST_to_SSA.registries -> StringOrder.Set.t

val buildLambdaLiftFunctionCatalog :
  AST_to_SSA.registries ->
  StringOrder.Set.t ->
  (string * AST.semanticType) FunctionIdMap.t ->
  LiftFunctions.functionCatalog

val mergeReturnTypes :
  (string * AST.semanticType) FunctionIdMap.t ->
  (string * AST.semanticType) FunctionIdMap.t ->
  (string * AST.semanticType) FunctionIdMap.t

val packageCatalogFunctionNames : StringOrder.Set.t

val buildPackageCatalogGenericCallers :
  SpecializationIdentity.genericFuncDefs -> StringOrder.Set.t

type checkedValueArtifact = {
  bindingCursor : int;
  typ : AST.semanticType;
  body : CheckedAST.expr;
}

val checkedValueArtifacts :
  CheckedAST.program -> checkedValueArtifact StringOrder.Map.t

type pipelineContext = {
  symbols : CheckedAST.symbols;
  target : Platform.target;
  typeCheckEnv : Types.typeCheckEnv;
  libraryShapes : ValueRendering.shapes;
  writtenEnvironment : WrittenChecking.environment option;
  checkedValues : checkedValueArtifact StringOrder.Map.t;
  keyFunctions : CheckedAST.functionDef FunctionIdMap.t;
  genericFuncDefs : SpecializationIdentity.genericFuncDefs;
  specRegistry : SpecializationIdentity.specRegistry;
  registries : AST_to_SSA.registries;
  baseFuncNames : StringOrder.Set.t;
  lambdaLiftFunctions : LiftFunctions.functionCatalog;
  lambdaLiftTypeReg : TypeRegistries.typeRegistry;
  lambdaLiftVariantLookup : LiftFunctions.variantCatalog;
  projectedMirRegistries : MIR.variantRegistry * MIR.recordRegistry;
  returnTypes : (string * AST.semanticType) FunctionIdMap.t;
  packageCatalogGenericCallers : StringOrder.Set.t;
}

val includeCompiledFunctions :
  graph:SpecializationIdentity.FunctionSet.t FunctionIdMap.t ->
  SSAANF.functionDef list ->
  pipelineContext ->
  pipelineContext

val extendLiftFunctions :
  pipelineContext ->
  AST_to_SSA.registries ->
  (string * AST.semanticType) FunctionIdMap.t ->
  SSAANF.functionDef list ->
  LiftFunctions.functionCatalog

val buildContext :
  ?parent:
    pipelineContext
    * (string * AST.semanticType) FunctionIdMap.t
    * SSAANF.functionDef list ->
  libraryShapes:ValueRendering.shapes ->
  Platform.target ->
  CheckedAST.symbols ->
  Types.typeCheckEnv ->
  checkedValueArtifact StringOrder.Map.t ->
  SpecializationIdentity.genericFuncDefs ->
  SpecializationIdentity.specRegistry ->
  AST_to_SSA.registries ->
  StringOrder.Set.t ->
  (string * AST.semanticType) FunctionIdMap.t ->
  pipelineContext

type preambleContext = {
  context : pipelineContext;
  symbolicFunctions : LIR.functionDef list;
  symbolicNames : StringOrder.Set.t;
  callGraphSummaries : FunctionSummary.functionSummary FunctionIdMap.t;
  symbolicCallGraph : SpecializationIdentity.FunctionSet.t FunctionIdMap.t;
}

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

type stdlibResult = {
  context : pipelineContext;
  allocatedFunctions : LIR.functionDef list;
  allocatedNames : StringOrder.Set.t;
  work : CompilationWork.t option;
  nativeLibraries : Backend_Arm64_CodeGen.library list;
  arm64Writes : ARM64CalleeClobbers.writes FunctionIdMap.t;
  callGraphSummaries : FunctionSummary.functionSummary FunctionIdMap.t;
  stdlibCallGraph : SpecializationIdentity.FunctionSet.t FunctionIdMap.t;
  equalityDependencies : SpecializationIdentity.FunctionSet.t;
  specializationBodies : SSAANF.functionDef FunctionIdMap.t;
  stdlibSsaFunctions : SSAANF.functionDef StringOrder.Map.t;
  stdlibFunctionIds : AST.functionId StringOrder.Map.t;
  stdlibDefinitionNames : string list;
  stdlibTestHelpers : StringOrder.Set.t;
  stdlibLaunchState : SpecializationIdentity.FunctionSet.t;
  stdlibLaunchInitializer : launchInitializer option;
  stdlibInlineCandidates : SSAANF.functionDef FunctionIdMap.t;
  stdlibSsaCallGraph : SpecializationIdentity.FunctionSet.t FunctionIdMap.t;
}

type compileContext =
  | StdlibOnly of stdlibResult
  | StdlibWithPreamble of stdlibResult * preambleContext

type packageCustomType = {
  hash : string;
  typeArguments : packageCustomType list;
}

type catalogPackageLocation = {
  visibleInBranches : string list;
  owner : string;
  modules : string list;
  name : string;
}

type packageValueEvaluatorState =
  | Available of AST.expr
  | Unavailable
  | EvaluationFailure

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

type packageValueCatalog =
  | PackageValueCatalog of packageValueCatalogEntry list

val emptyPackageValueCatalog : packageValueCatalog

type sourceUnit = {
  name : string;
  purpose : NameSyntax.SourceUnitPurpose.t;
  source : string;
}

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

val addFunctionNames :
  StringOrder.Set.t -> LIR.functionDef list -> StringOrder.Set.t

val overlayWrites :
  ARM64CalleeClobbers.writes FunctionIdMap.t ->
  FunctionSummary.functionSummary FunctionIdMap.t ->
  FunctionSummary.functionSummary FunctionIdMap.t ->
  ARM64CalleeClobbers.writes FunctionIdMap.t
