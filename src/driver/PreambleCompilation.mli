(* PreambleCompilation.mli - Compile reusable preamble contexts and their dependencies. *)
val buildPreambleContextFromAnalysis :
  sourceFile:string ->
  CompilationContexts.stdlibResult ->
  CompilationContexts.preambleAnalysis ->
  SpecializationIdentity.specializationResult ->
  CompilerOptions.passTimingRecorder option ->
  ( CompilationContexts.stdlibResult * CompilationContexts.preambleContext,
    string )
  result

val buildPackageContext :
  CompilationContexts.stdlibResult ->
  Validation.validatedSourceFile list ->
  ( CompilationContexts.stdlibResult * CompilationContexts.preambleContext,
    string )
  result
