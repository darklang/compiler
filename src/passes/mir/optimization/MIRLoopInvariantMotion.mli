(* MIRLoopInvariantMotion.mli - Build preheaders and hoist proven loop-invariant operations. *)
val applyLoopInvariantCodeMotionWithPurity :
  MIROptimizationFacts.puritySummary FunctionIdMap.t ->
  MIRLoopTopology.loopTopology ->
  MIR.cfg ->
  MIR.cfg * bool * MIRLoopTopology.loopTopology option

val applyLoopInvariantCodeMotion : MIR.cfg -> MIR.cfg * bool
