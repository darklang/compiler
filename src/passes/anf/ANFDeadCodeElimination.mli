(* ANFDeadCodeElimination.mli - Collect references for planning before SSA conversion. *)
val getCalledFunctions : ANF.functionDef -> SpecializationIdentity.FunctionSet.t

val buildCallGraph :
  ANF.functionDef list -> SpecializationIdentity.FunctionSet.t FunctionIdMap.t
