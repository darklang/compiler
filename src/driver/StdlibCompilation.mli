(* StdlibCompilation.mli - Build reusable standard-library functions and concrete specializations. *)
(* Validate disk-selected source bodies through the same native library pipeline. *)
val buildStdlibFromSources :
  ?recorder:CompilerOptions.passTimingRecorder ->
  Platform.target ->
  Validation.validatedSourceFile list ->
  (CompilationContexts.stdlibResult, string) result

(* [progress] hears each stage's name as it starts. Without [testParts]
   (default true) the result leaves out what only the test runner reads:
   optimized bodies, typed AST, type map. *)
val buildStdlibWithTrace :
  ?progress:(string -> unit) ->
  ?testParts:bool ->
  Platform.target ->
  CompilerOptions.passTimingRecorder option ->
  (CompilationContexts.stdlibResult, string) result

(* Imported test helpers are checked together without entering application scope. *)
val buildImportedTestStdlibWithTrace :
  ?testParts:bool ->
  Platform.target ->
  CompilerOptions.passTimingRecorder option ->
  (CompilationContexts.stdlibResult, string) result

(* The `Builtin.<name>` fns the upstream library calls only from items the
   compiler compiles, without the prefix. *)
val upstreamBuiltins : unit -> (string list, string) result

(* The methods of the compiler's own traits, as `<trait>.<method>`. *)
val traitMethods : unit -> (string list, string) result

val buildStdlib :
  ?progress:(string -> unit) ->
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
