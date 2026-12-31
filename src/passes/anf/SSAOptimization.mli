(* SSAOptimization.mli - Simplify typed high-level SSA before specialization. *)
val useCounts : SSAANF.functionDef -> int ANFConstants.TempMap.t

val optimizeFunctions :
  ANFConstants.optimizeContext ->
  ANFConstants.optimizeOptions ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list

val predecessorCounts : SSAANF.functionDef -> int SSAANF.LabelMap.t

val dominanceIntervals : SSAANF.functionDef -> (int * int) SSAANF.LabelMap.t
