(* Construct checked source from validated interpreter syntax. *)
type environment

val includeAllocatedFunctions : CheckedAST.symbols -> environment -> environment

(* Preserve checker errors for selected test declarations that failed to import. *)
val rememberUnavailableDeclarations :
  string StringOrder.Map.t -> environment -> environment

val contractTypes :
  environment -> WrittenTypeSupport.typeInventory * StringOrder.Set.t

val packageLocations : environment -> StringOrder.Set.t

(* Restrict source lookup and trait dispatch while retaining allocated symbols. *)
val withoutDeclarations :
  StringOrder.Set.t ->
  environment ->
  (environment * TraitCatalog.t, string) result

(* Mark these `__` names of a compiler-source environment as dark's own, so
   user code checked against it may reference them. *)
val declareDarkInternals : StringOrder.Set.t -> environment -> environment

val checkClosedProgram :
  Validation.validatedSourceFile ->
  (AST.semanticType * CheckedAST.program, string) result

val checkSimpleProgram :
  bool ->
  Validation.validatedSourceFile ->
  (AST.semanticType * CheckedAST.program, string) result

(* Library-only intermediate result. Close over unavailable imports and
   attach recursive groups before publishing the program. *)
val checkImports :
  optional:StringOrder.Set.t ->
  Validation.validatedSourceFile list ->
  (CheckedAST.program * environment * string StringOrder.Map.t, string) result

val checkSourceUnitsWithBase :
  ?savedMethods:HostedTraitCalls.methodCall list ->
  ?savedBounds:HostedTraitCalls.boundCall list ->
  environment option ->
  bool ->
  bool ->
  Validation.validatedSourceFile list ->
  (AST.semanticType * CheckedAST.program * environment, string) result

val checkSourceUnits :
  bool ->
  bool ->
  Validation.validatedSourceFile list ->
  (AST.semanticType * CheckedAST.program, string) result

val typeCheckEnvironment : CheckedAST.program -> Types.typeCheckEnv
