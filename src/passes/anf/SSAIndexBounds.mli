(* SSAIndexBounds.mli - Reuse established index bounds and version guarded scans. *)

val apply :
  ANFConstants.optimizeContext ->
  ANFConstants.optimizeOptions ->
  functionRegistry:TypeRegistries.functionRegistry ->
  version:bool ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
