(* The names an expression reads from outside itself. *)
val freeNames : WrittenTypes.expr -> string list
val directCallArity : string -> WrittenTypes.expr -> int option

(* Continuation inference and local recursive bindings from WrittenLetSupport.mli. *)
val check :
  WrittenLambdaSupport.expressionChecker ->
  WrittenTypeSupport.globals ->
  WrittenTypeSupport.locals ->
  WrittenCheckingState.t ->
  AST.semanticType option ->
  WrittenTypes.range ->
  WrittenTypes.letPattern ->
  AST.semanticType option ->
  WrittenTypes.expr ->
  WrittenTypes.expr ->
  (WrittenTypeSupport.checkedExpression, string) result
