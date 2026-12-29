(* RcBindingTypeInference.mli - Type recovery shared by pre-RC lowering. *)
type use =
  | Binding of ANF.tempId * ANF.cExpr * (unit -> use)
  | Condition of ANF.atom
  | Stop

val inferFromUse :
  RcTypeFacts.typeContext -> ANF.tempId -> ANF.cExpr -> use -> AST.semanticType

val inferBindingType :
  RcTypeFacts.typeContext ->
  ANF.tempId ->
  ANF.cExpr ->
  RcReturnAnalysis.returnAnnotatedExpr ->
  AST.semanticType
