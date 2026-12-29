(* PrepareFunctions.mli - Expose whole-program generic preparation entry points. *)
val monomorphize :
  ?prepare:(CheckedAST.program -> CheckedAST.program) ->
  CheckedAST.program ->
  (CheckedAST.program * SpecializationIdentity.specRegistry, string) result

val monomorphizeWithExternalDefs :
  ?prepare:(CheckedAST.program -> CheckedAST.program) ->
  available:SpecializationIdentity.specRegistry ->
  SpecializationIdentity.genericFuncDefs ->
  CheckedAST.program ->
  (CheckedAST.program * SpecializationIdentity.specRegistry, string) result
