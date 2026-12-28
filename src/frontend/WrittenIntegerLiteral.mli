(* Constraint validation and checked representation for a context-typed integer. *)
val validate : AST.semanticType -> int64 -> (unit, string) result

val contextualType :
  AST.semanticType option -> int64 -> (AST.semanticType, string) result

val expression : AST.semanticType -> int64 -> CheckedAST.expr
