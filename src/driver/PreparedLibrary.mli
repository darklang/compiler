(* PreparedLibrary.mli - Explicit standard-library inputs and outputs. *)
type kind = Compiler | HostTests | ImportedTests
type progress

val printJson : unit -> progress -> unit

(* Always build, then publish the complete product at the requested path. *)
val prepare :
  ?progress:(progress -> unit) ->
  ?decisions:UpstreamSelection.decisions ->
  kind ->
  Platform.target ->
  string ->
  (unit, string) result

(* With an explicit input, require a trusted product of this executable.
   Without one, compile from embedded sources without filesystem side effects. *)
val compile :
  ?progress:(progress -> unit) ->
  ?decisions:UpstreamSelection.decisions ->
  ?recorder:CompilerOptions.passTimingRecorder ->
  kind ->
  Platform.target ->
  string option ->
  (CompilationContexts.stdlibResult, string) result
