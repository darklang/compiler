(* RcSSAExclusiveLists.mli - Specialize consuming workers for exclusive list paths. *)
val specialize :
  audit:bool ->
  publish:bool ->
  TypeRegistries.functionRegistry ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
  * SSAANF.functionDef list
  * OwnedIR.callSignature FunctionIdMap.t
(** Returns the rewritten functions, extra entries and their combined contracts.
*)
