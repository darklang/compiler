(* SSAIntrinsics.mli - Canonicalize fixed-width arithmetic in typed SSA. *)
val canonicalize :
  TypeRegistries.functionIdRegistry ->
  TypeRegistries.functionRegistry ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
