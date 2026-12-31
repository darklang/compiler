(* SSAListBounds.mli - Version indexed list loops whose updates preserve length. *)

val split :
  scanReads:bool ->
  TypeRegistries.functionIdRegistry ->
  string FunctionIdMap.t ->
  TypeRegistries.functionRegistry ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list
