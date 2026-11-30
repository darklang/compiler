(* ExtractListRegions.mli - Recognize closed list computations and prove scalar scope eligibility. *)
type evidence

val evidence :
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  TypeRegistries.typeNameRegistry ->
  LoweringPrimitives.sumMetadata ->
  evidence

val scopeContracts :
  evidence ->
  (AST.semanticType CheckedAST.BindingIdMap.t ->
  CheckedAST.expr ->
  (AST.semanticType, string) result) ->
  CheckedAST.functionDef list ->
  Destruction.functionScopeContract FunctionIdMap.t

(* Releasing what [expr] binds or returns cannot invoke user code. *)
val scopeInert :
  evidence ->
  SpecializationIdentity.FunctionSet.t ->
  (AST.semanticType CheckedAST.BindingIdMap.t ->
  CheckedAST.expr ->
  (AST.semanticType, string) result) ->
  CheckedAST.expr ->
  bool

val tryExtract :
  evidence ->
  SpecializationIdentity.FunctionSet.t ->
  string FunctionIdMap.t ->
  AST.semanticType CheckedAST.BindingIdMap.t ->
  (AST.semanticType CheckedAST.BindingIdMap.t ->
  CheckedAST.expr ->
  (AST.semanticType, string) result) ->
  (CheckedAST.expr -> ClosureAnalysis.BindingSet.t) ->
  CheckedAST.expr ->
  ListRegion.functionalRegion option
