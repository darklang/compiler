(* PrepareFunctions.mli - Expose whole-program generic preparation entry points. *)
val monomorphize :
  ?prepare:Monomorphization.preparation ->
  CheckedAST.program ->
  (CheckedAST.program * SpecializationIdentity.specRegistry, string) result

val monomorphizeWithExternalDefs :
  ?prepare:Monomorphization.preparation ->
  available:SpecializationIdentity.specRegistry ->
  SpecializationIdentity.genericFuncDefs ->
  CheckedAST.program ->
  (CheckedAST.program * SpecializationIdentity.specRegistry, string) result
