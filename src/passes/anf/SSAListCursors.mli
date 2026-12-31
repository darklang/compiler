(* SSAListCursors.mli - Bounded cursor workers and reverse-consumer fusion. *)
val lower :
  AST.functionId StringOrder.Map.t ->
  string FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list
