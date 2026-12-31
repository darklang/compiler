(* Direct checked declarations and source-unit composition from WrittenDeclarations.mli. *)
type environment

type expressionChecker =
  WrittenCheckingState.owner ->
  WrittenTypeSupport.globals ->
  WrittenTypeSupport.locals ->
  CheckedAST.symbols ->
  AST.semanticType option ->
  WrittenTypes.expr ->
  (AST.semanticType * CheckedAST.expr * CheckedAST.symbols, string) result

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

val declareDarkInternals : StringOrder.Set.t -> environment -> environment

val checkTypeDeclaration :
  WrittenTypeSupport.internalAccess ->
  WrittenTypeSupport.typeInventory ->
  StringOrder.Set.t ->
  CheckedAST.symbols ->
  string list ->
  WrittenTypes.typeDecl ->
  (CheckedAST.topLevel * CheckedAST.symbols, string) result

val predeclareFunctions :
  WrittenTypeSupport.internalAccess ->
  WrittenTypeSupport.typeInventory ->
  WrittenSource.item list ->
  CheckedAST.symbols ->
  ( WrittenTypeSupport.functionSignature StringOrder.Map.t * CheckedAST.symbols,
    string )
  result

val checkFunction :
  expressionChecker ->
  WrittenTypeSupport.globals ->
  CheckedAST.symbols ->
  string list ->
  WrittenTypes.fnDecl ->
  (CheckedAST.functionDef * CheckedAST.symbols, string) result

val dependencies : CheckedAST.program -> StringOrder.Set.t StringOrder.Map.t

val attachRecursiveGroups :
  StringOrder.Set.t StringOrder.Map.t ->
  CheckedAST.program ->
  CheckedAST.program

val builtinFunctions : string list

(* The library builder must remove dependents of failed imports before
   attaching recursive groups and exposing the checked environment. *)
val checkItems :
  optional:StringOrder.Set.t ->
  ?useNonReturningBody:(string -> bool) ->
  ?savedMethods:HostedTraitCalls.methodCall list ->
  ?savedBounds:HostedTraitCalls.boundCall list ->
  expressionChecker ->
  environment option ->
  bool ->
  bool ->
  WrittenSource.item list ->
  ( AST.semanticType
    * CheckedAST.program
    * environment
    * string StringOrder.Map.t,
    string )
  result
