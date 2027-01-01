(* SpecializeStringScanners.mli - Fuse direct String.toList calls with recursive scanners. *)
val run :
  calledFunctions:
    (CheckedAST.expr -> AST.functionId list -> AST.functionId list) ->
  mapCalls:
    ((AST.functionId -> CheckedAST.expr NonEmptyList.t -> CheckedAST.expr) ->
    CheckedAST.expr ->
    CheckedAST.expr) ->
  CheckedAST.program ->
  CheckedAST.program
