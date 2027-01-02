(* CheckedExpressionMap.mli - Thread a rewrite state through checked subexpressions. *)
val mapExpr :
  ('state -> CheckedAST.expr -> CheckedAST.expr * 'state) ->
  'state ->
  CheckedAST.expr ->
  CheckedAST.expr * 'state

val inlineArgument :
  AST.bindingId -> CheckedAST.expr -> CheckedAST.expr -> CheckedAST.expr option
(** View a binding as a single call argument without duplicating or reordering
    computations. Only commit the view after successful specialization. *)
