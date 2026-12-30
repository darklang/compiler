(* LoweringTypeInference.mli - Recover checked expression types for representation-directed ANF lowering. *)
val inferTypeCore :
  LoweringPrimitives.sumMetadata ->
  TypeRegistries.typeNameRegistry ->
  CheckedAST.expr ->
  AST.semanticType CheckedAST.BindingIdMap.t ->
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  TypeRegistries.functionRegistry ->
  TypeRegistries.functionNameRegistry ->
  AST.moduleRegistry ->
  (AST.semanticType, string) result

val inferWithLookup :
  LoweringPrimitives.sumMetadata ->
  TypeRegistries.typeNameRegistry ->
  CheckedAST.expr ->
  AST.semanticType CheckedAST.BindingIdMap.t ->
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  (AST.functionId -> (string * AST.semanticType) option) ->
  TypeRegistries.functionNameRegistry ->
  AST.moduleRegistry ->
  (AST.semanticType, string) result


val validateCallbackArguments :
  (CheckedAST.expr -> (AST.semanticType, string) result) ->
  (string * AST.semanticType) FunctionIdMap.t ->
  AST.functionId ->
  CheckedAST.expr list ->
  (unit, string) result
