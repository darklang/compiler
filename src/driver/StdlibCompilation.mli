(* StdlibCompilation.mli - Build reusable standard-library functions and concrete specializations. *)
(* Validate disk-selected source bodies through the same native library pipeline. *)
val buildStdlibFromSources :
  ?recorder:CompilerOptions.passTimingRecorder ->
  Platform.target ->
  Validation.validatedSourceFile list ->
  (CompilationContexts.stdlibResult, string) result

(* Finish the target-independent passes now. Each call to the returned
   function lowers the same optimized SSA for the requested target. *)
val prepareStdlib :
  ?progress:(string -> unit) ->
  ?testParts:bool ->
  ?decisions:UpstreamSelection.decisions ->
  ?withTests:bool ->
  CompilerOptions.passTimingRecorder option ->
  ( Platform.target -> (CompilationContexts.stdlibResult, string) result,
    string )
  result

(* [progress] hears each stage's name as it starts. Without [testParts]
   (default true) the result leaves out what only the test runner reads:
   optimized bodies, typed AST, type map. *)
val buildStdlibWithTrace :
  ?progress:(string -> unit) ->
  ?testParts:bool ->
  ?decisions:UpstreamSelection.decisions ->
  ?withTests:bool ->
  Platform.target ->
  CompilerOptions.passTimingRecorder option ->
  (CompilationContexts.stdlibResult, string) result

(* Which imported declarations darkc compiles (UpstreamSelection), shared by
   the two test library builds when passed as [decisions]. *)
val selection : unit -> (UpstreamSelection.decisions, string) result

(* The selected library's functions, values and trait methods, by name. *)
val selectedNames :
  ?decisions:UpstreamSelection.decisions -> unit -> (string list, string) result

val buildStdlib :
  ?progress:(string -> unit) ->
  ?decisions:UpstreamSelection.decisions ->
  Platform.target ->
  (CompilationContexts.stdlibResult, string) result

val buildStdlibSpecializations :
  CompilationContexts.stdlibResult ->
  SpecializationIdentity.SpecSet.t ->
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  CheckedAST.symbols ->
  CompilerOptions.passTimingRecorder option ->
  (CompilationContexts.stdlibResult, string) result
