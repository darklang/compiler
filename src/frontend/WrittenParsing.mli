(* WrittenParsing.mli - Executable source parsing with rendered diagnostics. *)
val parse :
  ?origin:WrittenTypes.fnOrigin ->
  Validation.mode ->
  string ->
  (Validation.validatedSourceFile, string) result
