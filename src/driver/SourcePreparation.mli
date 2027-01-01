(* SourcePreparation.mli - Prepare checked declarations through specialization and closure lowering. *)
val extractReturnTypes :
  TypeRegistries.functionRegistry -> (string * AST.semanticType) FunctionIdMap.t

val emptyRegistries : AST.moduleRegistry -> AST_to_SSA.registries

val liftLambdasWithBase :
  TypeRegistries.typeRegistry ->
  LiftFunctions.variantCatalog ->
  LiftFunctions.functionCatalog ->
  CompilerOptions.passTimingRecorder option ->
  CheckedAST.program ->
  (CheckedAST.program, string) result

val mergeSpecRegistries :
  SpecializationIdentity.specRegistry ->
  SpecializationIdentity.specRegistry ->
  SpecializationIdentity.specRegistry

val collectLocalSpecs :
  SpecializationIdentity.genericFuncDefs ->
  CheckedAST.program ->
  SpecializationIdentity.SpecSet.t

type monomorphizationMode =
  | Monomorphize of SpecializationIdentity.genericFuncDefs option
  | ReplaceTypeApps of SpecializationIdentity.specRegistry

val importInheritedValues :
  CompilerOptions.passTimingRecorder option ->
  CompilationContexts.checkedValueArtifact StringOrder.Map.t ->
  CheckedAST.program ->
  CheckedAST.program

val materializeProgramValues : CheckedAST.program -> CheckedAST.program

val prepareProgramForSSA :
  ?prepare:(CheckedAST.program -> CheckedAST.program) ->
  available:SpecializationIdentity.specRegistry ->
  monomorphizationMode ->
  TypeRegistries.typeRegistry ->
  LiftFunctions.variantCatalog ->
  StringOrder.Set.t ->
  LiftFunctions.functionCatalog ->
  CompilationContexts.checkedValueArtifact StringOrder.Map.t ->
  CompilerOptions.passTimingRecorder option ->
  CheckedAST.program ->
  (CheckedAST.program, string) result

val buildRegistriesForProgram :
  CompilerOptions.passTimingRecorder option ->
  CheckedAST.symbols option ->
  CheckedAST.symbols ->
  bool ->
  AST.moduleRegistry ->
  AST_to_SSA.registries ->
  AST.typeDef list ->
  CheckedAST.functionDef list ->
  AST_to_SSA.registries * AST_to_SSA.registries * CheckedAST.functionDef list

val prepareDiagnosticRenderers :
  ValueRendering.shapes ->
  Types.typeCheckEnv ->
  SpecializationIdentity.genericFuncDefs ->
  (string -> bool) ->
  SpecializationIdentity.specRegistry ->
  CheckedAST.program ->
  (CheckedAST.program * SpecializationIdentity.specRegistry, string) result

type declarationConversion = {
  libraryShapes : ValueRendering.shapes;
  specRegistry : SpecializationIdentity.specRegistry;
  symbols : CheckedAST.symbols;
  functions : SSAANF.functionDef list;
  registries : AST_to_SSA.registries;
  localReturnTypes : (string * AST.semanticType) FunctionIdMap.t;
}

val splitDeclarations :
  CheckedAST.program ->
  (AST.typeDef list * CheckedAST.functionDef list, string) result

val convertTypedDeclarationsWithTrace :
  CompilerOptions.passTimingRecorder option ->
  CompilationContexts.pipelineContext option ->
  monomorphizationMode ->
  Types.typeCheckEnv ->
  CheckedAST.program ->
  (declarationConversion, string) result

val convertTypedDeclarations :
  CompilationContexts.pipelineContext option ->
  monomorphizationMode ->
  Types.typeCheckEnv ->
  CheckedAST.program ->
  (declarationConversion, string) result

type userPlan

val planUserProgram :
  CompilationContexts.pipelineContext ->
  monomorphizationMode ->
  Types.typeCheckEnv ->
  CompilerOptions.passTimingRecorder option ->
  CheckedAST.program ->
  (userPlan, string) result

val extendForExpression :
  (CompilationContexts.stdlibResult ->
   SpecializationIdentity.SpecSet.t ->
   (CompilationContexts.stdlibResult, string) result) ->
  CompilationContexts.stdlibResult ->
  userPlan ->
  (CompilationContexts.stdlibResult * userPlan, string) result

val lowerUserProgram :
  ?work:CompilationWork.producer ->
  CompilerOptions.passTimingRecorder option ->
  userPlan ->
  (AST_to_SSA.userOnlyResult, string) result

val convertTypedProgramToUserOnly :
  CompilationContexts.pipelineContext ->
  CheckedAST.program ->
  (AST_to_SSA.userOnlyResult, string) result

val convertTypedProgramToUserOnlyWithTrace :
  CompilationContexts.pipelineContext ->
  CompilerOptions.passTimingRecorder option ->
  CheckedAST.program ->
  (AST_to_SSA.userOnlyResult, string) result

val tryDeleteFile : string -> unit

(* Native process start data passed explicitly by the execution boundary. *)
type processStartInfo = {
  fileName : string;
  arguments : string list;
  environment : (string * string) list;
  stdin : Unix.file_descr;
  stdout : Unix.file_descr;
  stderr : Unix.file_descr;
}

val tryStartProcess : processStartInfo -> (int, string) result
