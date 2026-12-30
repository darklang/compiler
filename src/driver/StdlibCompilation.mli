(* StdlibCompilation.mli - Build reusable standard-library functions and concrete specializations. *)
type kind = Compiler | Tests

(* Validate the ledger's checked program through the same native pipeline. *)
val buildCheckedStdlib :
  recorder:CompilerOptions.passTimingRecorder ->
  Platform.target ->
  UpstreamSelection.checked ->
  (CompilationContexts.stdlibResult, string) result

(* Select and optimize once. Each call to the returned function lowers the
   same SSA for one target. Tests include upstream helpers and retain the
   typed AST, optimized bodies and type map used by the runner. *)
val prepareStdlib :
  ?progress:(string -> unit) ->
  kind ->
  CompilerOptions.passTimingRecorder option ->
  ( Platform.target -> (CompilationContexts.stdlibResult, string) result,
    string )
  result

val selectedNames : unit -> (string list, string) result

val forLocalTests :
  CompilationContexts.stdlibResult ->
  (CompilationContexts.stdlibResult, string) result

type specializationScope =
  | Library
  | Preamble of CheckedAST.program * CheckedAST.symbols

val buildStdlibSpecializations :
  sourceFile:string ->
  CompilationContexts.stdlibResult ->
  specializationScope ->
  SpecializationIdentity.SpecSet.t ->
  CompilerOptions.passTimingRecorder option ->
  (CompilationContexts.stdlibResult, string) result
