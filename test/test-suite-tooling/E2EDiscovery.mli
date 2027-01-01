(* E2EDiscovery.mli - Discover fixtures using only per-test source metadata. *)
open Dark_compiler

type discoveries

val prepareLibrary :
  recorder:CompilerOptions.passTimingRecorder ->
  Platform.target ->
  string option ->
  string array ->
  (CompilationContexts.stdlibResult * discoveries, string) result

val testsForFile :
  discoveries -> string -> (E2EFormat.e2eTest list, string) result

val loadE2ETests :
  ?discovered:discoveries ->
  string array ->
  E2EFormat.e2eTest array * (string * string) list
