(* Monomorphization.mli - Solve reachable generic instances and replace type applications. *)
val collectTypeApps :
  CheckedAST.symbols -> CheckedAST.expr -> SpecializationIdentity.SpecSet.t

val collectTypeAppsFromFunc :
  CheckedAST.symbols ->
  CheckedAST.functionDef ->
  SpecializationIdentity.SpecSet.t

val collectProgramSpecs : CheckedAST.program -> SpecializationIdentity.SpecSet.t

type dependencyPlan = private {
  local : SpecializationIdentity.specializationResult;
  inherited : SpecializationIdentity.SpecSet.t;
}

val planDependencies :
  available:SpecializationIdentity.specRegistry ->
  local:SpecializationIdentity.genericFuncDefs ->
  inherited:SpecializationIdentity.genericFuncDefs ->
  CheckedAST.program ->
  (dependencyPlan, string) result

val collectCalledFunctions :
  CheckedAST.expr -> SpecializationIdentity.FunctionSet.t

val specializeFromSpecs :
  ?available:SpecializationIdentity.specRegistry ->
  CheckedAST.symbols ->
  SpecializationIdentity.genericFuncDefs ->
  SpecializationIdentity.SpecSet.t ->
  (SpecializationIdentity.specializationResult, string) result

val replaceTypeApps : CheckedAST.symbols -> CheckedAST.expr -> CheckedAST.expr

val replaceTypeAppsWithRegistry :
  CheckedAST.symbols ->
  SpecializationIdentity.specRegistry ->
  CheckedAST.expr ->
  (CheckedAST.expr, string) result

val replaceTypeAppsInFunc :
  CheckedAST.symbols -> CheckedAST.functionDef -> CheckedAST.functionDef

val replaceTypeAppsInFuncWithRegistry :
  CheckedAST.symbols ->
  SpecializationIdentity.specRegistry ->
  CheckedAST.functionDef ->
  (CheckedAST.functionDef, string) result

val replaceTypeAppsInProgramWithRegistry :
  SpecializationIdentity.specRegistry ->
  CheckedAST.program ->
  (CheckedAST.program, string) result

val registryWithExternalSpecs :
  SpecializationIdentity.specRegistry ->
  SpecializationIdentity.SpecSet.t ->
  SpecializationIdentity.specRegistry

type preparation =
  | ComparisonHelpers of {
      env : Types.typeCheckEnv;
      isCompiled : string -> bool;
    }
  | WholeProgram of (CheckedAST.program -> CheckedAST.program)

val monomorphizeWithGenericFuncDefs :
  ?prepare:preparation ->
  available:SpecializationIdentity.specRegistry ->
  SpecializationIdentity.genericFuncDefs ->
  CheckedAST.program ->
  (CheckedAST.program * SpecializationIdentity.specRegistry, string) result

val programNeedsLambdaLowering : StringOrder.Set.t -> CheckedAST.program -> bool
