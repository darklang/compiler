(* SpecializeStringScanners.mli - Fuse direct String.toList calls with recursive scanners. *)
val run :
  calledFunctions:
    (CheckedAST.expr -> AST.functionId list -> AST.functionId list) ->
  CheckedAST.program ->
  CheckedAST.program
