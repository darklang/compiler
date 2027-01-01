(* CharacterLists.mli - Fuse checked character list conversions before closure lifting. *)
val run :
  mayCall:(AST.functionId -> (AST.functionId -> bool) -> bool) ->
  CheckedAST.program ->
  CheckedAST.program
