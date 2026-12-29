(* MIRLoopBounds.mli - Eliminate counted-loop checks proved by the loop guard. *)
val apply :
  MIRLoopTopology.loopTopology ->
  MIRGraphAnalysis.dominators Lazy.t ->
  MIR.cfg ->
  MIR.cfg * bool
