(* SSAListMapFold.mli - Fuse a single-use Int64 list map into its left fold. *)
val fuse :
  AST.functionId StringOrder.Map.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list
