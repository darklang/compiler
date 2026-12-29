(* RcSSAContractVerification.mli - Check lowered SSA signatures and direct calls against ownership contracts. *)
val verify :
  RcTypeFacts.typeContext ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  (unit, string) result
