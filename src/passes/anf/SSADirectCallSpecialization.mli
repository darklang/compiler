(* SSADirectCallSpecialization.mli - Specialize direct calls on typed SSA blocks. *)
type specialization = {
  functions : SSAANF.functionDef list;
  cloneOrigins : AST.functionId FunctionIdMap.t;
}

val analyzeProgram : SSAANF.functionDef list -> DirectCallFacts.programAnalysis

val removeUnusedRematerializedValues :
  string FunctionIdMap.t -> SSAANF.functionDef -> SSAANF.functionDef

val specializeProgramWithFunctionNames :
  ?compiledApart:(AST.functionId -> bool) ->
  functionIds:TypeRegistries.functionIdRegistry ->
  string FunctionIdMap.t ->
  SSAANF.functionDef list ->
  specialization
