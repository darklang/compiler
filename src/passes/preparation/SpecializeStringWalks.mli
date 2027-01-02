(* SpecializeStringWalks.mli - Specialize contiguous prefix scans over grapheme lists. *)
val run :
  mayCall:(AST.functionId -> (AST.functionId -> bool) -> bool) ->
  CheckedAST.program ->
  CheckedAST.program
