(* RcSSAContractVerification.mli - Check lowered SSA signatures and direct calls against ownership contracts. *)
val verify :
  RcTypeFacts.typeContext ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  (unit, string) result

val verifyTransfers :
  eligibleCollection:(AST.semanticType -> bool) ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef ->
  (unit, string) result
(** Check the transferred units of consuming calls and block edges after RC
    insertion, independently of the emitter's liveness and transfer sets. *)

val verifyAllTransfers :
  eligibleCollection:(AST.semanticType -> bool) ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  (unit, string) result
