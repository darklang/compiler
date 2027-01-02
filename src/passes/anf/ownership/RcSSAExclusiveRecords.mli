(* RcSSAExclusiveRecords.mli - Omit record reuse guards on proven private calls. *)
val specialize :
  audit:bool ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
  * SSAANF.functionDef list
  * OwnedIR.callSignature FunctionIdMap.t
(** Specialize local direct calls after reference-count insertion. Leak checking
    asserts the removed precondition at each write. *)
