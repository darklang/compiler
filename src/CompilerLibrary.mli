(* CompilerLibrary.mli - Compile a validated request using its explicit source-context plan. *)
val compile :
  CompilationContexts.compileRequest -> CompilerOptions.compileReport

(* Source trees correspond one-for-one to the request's named source units. *)
val compileWritten :
  CompilationContexts.compileRequest ->
  WrittenTypes.sourceFile list ->
  CompilerOptions.compileReport

(* Return only library-owned results, ready for the next expression in the
   same visibility scope. Private preambles keep their own library. *)
val compileForSuite :
  CompilationContexts.compileRequest ->
  WrittenTypes.sourceFile list ->
  CompilationContexts.stdlibResult * CompilerOptions.compileReport
