(* UserCompilation.mli - Compile a user source unit through the typed pipeline stages. *)
val compileUserWithPlan :
  share:bool ->
  ?writtenSources:WrittenTypes.sourceFile option list ->
  PackageCatalog.userCompilePlan ->
  CompilationContexts.stdlibResult * CompilerOptions.compileReport
