(* ConstantData.mli - Build large constant SSA values from data instead of code. *)
val rewrite :
  TypeRegistries.functionIdRegistry -> SSAANF.functionDef list -> SSAANF.functionDef list
