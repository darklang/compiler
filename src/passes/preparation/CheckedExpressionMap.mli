(* CheckedExpressionMap.mli - Thread a rewrite state through checked subexpressions. *)
val mapExpr :
  ('state -> CheckedAST.expr -> CheckedAST.expr * 'state) ->
  'state ->
  CheckedAST.expr ->
  CheckedAST.expr * 'state
