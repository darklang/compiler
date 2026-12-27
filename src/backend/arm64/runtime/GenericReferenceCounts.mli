val generateGenericDestroyHelper :
  string ->
  int ->
  MemoryModel.rcReleasePlan ->
  ARM64CodeGenTypes.codeGenContext ->
  Symbolic.instr list

val generatePlannedGenericRefCountDecHelper :
  string ->
  LIR.arm64PlannedGenericDecHelper ->
  ARM64CodeGenTypes.codeGenContext ->
  Symbolic.instr list

val plannedGenericRefCountDecHelperCacheKey :
  AST.functionId -> string -> LIR.functionDef

val isPlannedGenericRefCountDecHelperCacheKey : LIR.functionDef -> bool
