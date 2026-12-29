(* LoweringExpressions.mli - Tie recursive ANF lowering handlers and list-region selection together. *)
val lowerExpressionCore :
  TypeRegistries.functionIdRegistry -> LoweringCallbacks.expressionLowerer

val toAtomCore :
  TypeRegistries.functionIdRegistry -> LoweringCallbacks.atomLowerer

val lowerBoundAtomCore :
  TypeRegistries.functionIdRegistry -> LoweringCallbacks.boundAtomLowerer
