(* RcTypeFacts.mli - Track ANF value types and immutable context projections for RC insertion. *)
module TempMap = InliningCommon.TempMap

type typeContext = {
  typeReg : TypeRegistries.typeRegistry;
  variantLookup : LoweringPrimitives.variantLookup;
  sumShapeReg : MemoryModel.rcSumShapeRegistry;
  funcReg : TypeRegistries.functionRegistry;
  funcParams : (string * AST.semanticType) list StringOrder.Map.t;
  tempTypes : AST.semanticType TempMap.t;
  closureFuncs : AST.functionId TempMap.t;
  recordFields : (string * AST.semanticType) list StringOrder.Map.t;
  recordParams : string list StringOrder.Map.t;
}

val create :
  TypeRegistries.typeRegistry ->
  LoweringPrimitives.variantLookup ->
  MemoryModel.rcSumShapeRegistry ->
  TypeRegistries.functionRegistry ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  string list StringOrder.Map.t ->
  typeContext

val withTempTypes : typeContext -> AST.semanticType TempMap.t -> typeContext
val addClosureFunc : typeContext -> ANF.tempId -> AST.functionId -> typeContext
val tryGetClosureFunc : typeContext -> ANF.atom -> AST.functionId option
val tryGetType : typeContext -> ANF.tempId -> AST.semanticType option

val tryGetFuncReturnTypeFromReg :
  typeContext -> AST.functionId -> AST.semanticType option

val inferAtomType : typeContext -> ANF.atom -> AST.semanticType option

val fixedField :
  AST.semanticType TempMap.t ->
  ANF.cExpr ->
  (ANF.tempId * AST.semanticType) option
(** The parent and declared field type of a record or tuple projection. *)

val inferCExprType : typeContext -> ANF.cExpr -> AST.semanticType option
