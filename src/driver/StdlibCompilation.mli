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
   SSA bodies used by the runner. *)
val prepareStdlib :
  ?progress:(string -> unit) ->
  ?onUpstream:(string -> SourceInventory.parsed -> unit) ->
  kind ->
  CompilerOptions.passTimingRecorder option ->
  ( Platform.target -> (CompilationContexts.stdlibResult, string) result,
    string )
  result

val selectedNames : unit -> (string list, string) result

val forLocalTests :
  CompilationContexts.stdlibResult ->
  (CompilationContexts.stdlibResult, string) result

(* The current preamble may also need private, file-specific layouts. *)
type preambleLibraries = {
  shared : CompilationContexts.stdlibResult;
  current : CompilationContexts.stdlibResult;
}

val extendForExpression :
  sourceFile:string ->
  CompilerOptions.passTimingRecorder option ->
  CompilationContexts.stdlibResult ->
  SourcePreparation.userPlan ->
  (CompilationContexts.stdlibResult * SourcePreparation.userPlan, string) result

val buildStdlibSpecializations :
  sourceFile:string ->
  CompilationContexts.stdlibResult ->
  CheckedAST.program ->
  Monomorphization.dependencyPlan ->
  CompilerOptions.passTimingRecorder option ->
  (preambleLibraries, string) result
