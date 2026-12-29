(* RcSSAContractVerification.mli - Check lowered SSA signatures and direct calls against ownership contracts. *)
val verify :
  RcTypeFacts.typeContext ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  (unit, string) result

val verifyTransfers :
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef ->
  (unit, string) result
(** Check the transferred units of single-input consuming calls after RC
    insertion, independently of the emitter's liveness and transfer sets. *)
