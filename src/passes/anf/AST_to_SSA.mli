(* AST_to_SSA.mli - Assemble typed function conversion and declaration registries. *)
[@@@warning "-30"]

type userOnlyResult = {
  symbols : CheckedAST.symbols;
  scopeContracts : Destruction.functionScopeContract FunctionIdMap.t;
  inertFunctionScopes : SpecializationIdentity.FunctionSet.t;
  userFunctions : SSAANF.functionDef list;
  ownershipContracts : OwnedIR.callSignature FunctionIdMap.t;
  nonInlineableFunctionNames : SpecializationIdentity.FunctionSet.t;
  mainExpr : LoweringCode.t * ANF.varGen;
  typeReg : TypeRegistries.typeRegistry;
  typeNames : TypeRegistries.typeNameRegistry;
  recordFieldsReg : (string * AST.semanticType) list StringOrder.Map.t;
  recordTypeParamsReg : string list StringOrder.Map.t;
  variantLookup : LoweringPrimitives.variantLookup;
  sumMetadata : LoweringPrimitives.sumMetadata;
  localRecordFieldsReg : (string * AST.semanticType) list StringOrder.Map.t;
  localVariantLookup : LoweringPrimitives.variantLookup;
  rcSumShapeReg : MemoryModel.rcSumShapeRegistry;
  funcReg : TypeRegistries.functionRegistry;
  functionIds : TypeRegistries.functionIdRegistry;
  functionNames : TypeRegistries.functionNameRegistry;
  localReturnTypes : (string * AST.semanticType) FunctionIdMap.t;
  funcParams : (string * AST.semanticType) list StringOrder.Map.t;
  moduleRegistry : AST.moduleRegistry;
  recursiveMembers : AST.loweredRecursiveMember FunctionIdMap.t;
}

type registries = {
  scopeContracts : Destruction.functionScopeContract FunctionIdMap.t;
  inertFunctionScopes : SpecializationIdentity.FunctionSet.t;
  typeReg : TypeRegistries.typeRegistry;
  typeNames : TypeRegistries.typeNameRegistry;
  recordFieldsReg : (string * AST.semanticType) list StringOrder.Map.t;
  recordTypeParamsReg : string list StringOrder.Map.t;
  variantLookup : LoweringPrimitives.variantLookup;
  sumMetadata : LoweringPrimitives.sumMetadata;
  rcSumShapeReg : MemoryModel.rcSumShapeRegistry;
  funcReg : TypeRegistries.functionRegistry;
  functionIds : TypeRegistries.functionIdRegistry;
  functionNames : TypeRegistries.functionNameRegistry;
  funcParams : (string * AST.semanticType) list StringOrder.Map.t;
  moduleRegistry : AST.moduleRegistry;
  recursiveMembers : AST.loweredRecursiveMember FunctionIdMap.t;
}

type functionConversion = {
  functions : SSAANF.functionDef list;
  varGen : ANF.varGen;
  ownershipContracts : OwnedIR.callSignature FunctionIdMap.t;
}

val lowerExpressionWithMetadata :
  TypeRegistries.typeNameRegistry ->
  CheckedAST.expr ->
  ANF.varGen ->
  TypeRegistries.varEnv ->
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  TypeRegistries.functionRegistry ->
  AST.moduleRegistry ->
  (LoweringCode.t * ANF.varGen, string) result

val lowerExpression :
  CheckedAST.expr ->
  ANF.varGen ->
  TypeRegistries.varEnv ->
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  TypeRegistries.functionRegistry ->
  AST.moduleRegistry ->
  (LoweringCode.t * ANF.varGen, string) result

val allocateTypedParams :
  (AST.bindingId * AST.semanticType) list ->
  ANF.varGen ->
  ANF.typedParam list * ANF.varGen

val lowerFunction :
  CheckedAST.symbols ->
  CheckedAST.functionDef ->
  ANF.varGen ->
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  TypeRegistries.functionRegistry ->
  AST.moduleRegistry ->
  (LoweringCode.definition * ANF.varGen, string) result

val loweredRecursiveMemberRegistry :
  CheckedAST.functionDef list -> AST.loweredRecursiveMember FunctionIdMap.t

val splitDeclarations :
  CheckedAST.program ->
  (AST.typeDef list * CheckedAST.functionDef list, string) result

val splitTopLevels :
  CheckedAST.program ->
  ( AST.typeDef list * CheckedAST.functionDef list * CheckedAST.expr,
    string )
  result

val buildAliasRegistry : AST.typeDef list -> TypeRegistries.aliasRegistry

val resolveAliasesInFunctions :
  TypeRegistries.aliasRegistry ->
  CheckedAST.functionDef list ->
  CheckedAST.functionDef list

val buildRegistriesWithTrace :
  (string -> float -> unit) option ->
  CheckedAST.symbols ->
  AST.moduleRegistry ->
  AST.typeDef list ->
  TypeRegistries.aliasRegistry ->
  CheckedAST.functionDef list ->
  registries

val buildRegistries :
  CheckedAST.symbols ->
  AST.moduleRegistry ->
  AST.typeDef list ->
  TypeRegistries.aliasRegistry ->
  CheckedAST.functionDef list ->
  registries

val buildOverlayRegistriesWithTrace :
  ?base:registries ->
  (string -> float -> unit) option ->
  CheckedAST.symbols ->
  AST.moduleRegistry ->
  AST.typeDef list ->
  TypeRegistries.aliasRegistry ->
  CheckedAST.functionDef list ->
  registries

val buildOverlayRegistries :
  CheckedAST.symbols ->
  AST.moduleRegistry ->
  AST.typeDef list ->
  TypeRegistries.aliasRegistry ->
  CheckedAST.functionDef list ->
  registries

val mergeRegistriesWithTrace :
  (string -> float -> unit) option -> registries -> registries -> registries

val mergeRegistries : registries -> registries -> registries

val typeContext : registries -> RcTypeFacts.typeContext

val convertFunctionsWithOwnershipWithTrace :
  (string -> float -> unit) option ->
  CheckedAST.symbols ->
  registries ->
  ANF.varGen ->
  CheckedAST.functionDef list ->
  (functionConversion, string) result

val convertFunctionsWithOwnership :
  CheckedAST.symbols ->
  registries ->
  ANF.varGen ->
  CheckedAST.functionDef list ->
  (functionConversion, string) result

val convertFunctions :
  CheckedAST.symbols ->
  registries ->
  ANF.varGen ->
  CheckedAST.functionDef list ->
  (SSAANF.functionDef list * ANF.varGen, string) result

val lowerMainExpression :
  registries ->
  ANF.varGen ->
  CheckedAST.expr ->
  (LoweringCode.t * ANF.varGen, string) result

val registriesOfUserOnly : userOnlyResult -> registries

val synthesizeEntryFunction :
  registries ->
  AST.functionId ->
  string ->
  AST.semanticType ->
  LoweringCode.t * ANF.varGen ->
  (SSAANF.functionDef, string) result
