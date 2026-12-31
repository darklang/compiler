val summarizePrecomputedReleasePlan :
  bool -> MemoryModel.rcReleasePlan -> ARM64CodeGenTypes.rcReleasePlanSummary

val precomputedEmptyRcHelperRequirements :
  ARM64CodeGenTypes.rcHelperRequirements

val addPrecomputedReleasePlanRequirements :
  ARM64CodeGenTypes.rcReleasePlanSummary ->
  ARM64CodeGenTypes.rcHelperRequirements ->
  ARM64CodeGenTypes.rcHelperRequirements

val planFunctionArm64RcRequirements :
  LIR.functionCodegenFacts ->
  ARM64CodeGenTypes.rcHelperRequirements

val planRawSlotInitRetainTargets :
  MemoryPlanning.releaseTypes ->
  LIR.functionCodegenFacts ->
  LIR.functionCodegenFacts

val mergePrecomputedRcHelperRequirements :
  ARM64CodeGenTypes.rcHelperRequirements ->
  ARM64CodeGenTypes.rcHelperRequirements ->
  ARM64CodeGenTypes.rcHelperRequirements
