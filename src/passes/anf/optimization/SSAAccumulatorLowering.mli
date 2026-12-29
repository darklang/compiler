(* SSAAccumulatorLowering.mli - Lower recursive SSA returns through accumulators and constructor destinations. *)
val lower :
  ANFConstants.optimizeContext ->
  SpecializationIdentity.FunctionSet.t ->
  AST.functionId StringOrder.Map.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
