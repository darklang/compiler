(* SSAListFallback.mli - Specialize checked list results that return their input on failure. *)
val specialize :
  RcTypeFacts.typeContext ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list
(** Rewrite exact result eliminations and return the extra definitions to
    publish to separately compiled callers. Both still require RC insertion. *)
