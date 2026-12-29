(* SSACallGraph.mli - Collect function references and launch-state reads on SSA blocks. *)
val addReferences :
  SSAANF.functionDef ->
  SpecializationIdentity.FunctionSet.t ->
  SpecializationIdentity.FunctionSet.t

val build :
  SSAANF.functionDef list ->
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t

val referencesFromFunctions :
  SSAANF.functionDef list -> SpecializationIdentity.FunctionSet.t

val readsExecutableState : SSAANF.functionDef -> bool
