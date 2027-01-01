(* SSABytesFold.mli - Fuse a byte buffer conversion with its sole fold. *)
val fuse :
  AST.functionId StringOrder.Map.t ->
  (string * AST.semanticType) FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list
