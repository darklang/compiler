(* SSAListPartition.mli - Fuse a stable scalar comparison partition. *)
val fuse :
  AST.functionId StringOrder.Map.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list
