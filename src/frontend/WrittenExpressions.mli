(* Complete direct source-expression checking with contextual inference. *)
val checkExpression : WrittenLambdaSupport.expressionChecker
val builtinLiteral : string -> (AST.semanticType * CheckedAST.expr) option
