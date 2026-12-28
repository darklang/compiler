(* GenericReferenceCounts.mli - Fixed-layout destruction helpers. *)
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
