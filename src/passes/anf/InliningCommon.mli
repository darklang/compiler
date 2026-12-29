(* InliningCommon.mli - Call eligibility, external candidate analysis, and ANF renaming. *)
type inliningConfig = {
  maxFunctionSize : int;
  maxInlineDepth : int;
  maxExternalInlineSites : int;
  maxBoundedLoopIterations : int;
  maxBoundedLoopExpansion : int;
  maxProjectedTupleInlineSize : int;
  maxProjectedTupleInlineSites : int;
}

val defaultConfig : inliningConfig

module TempMap : Map.S with type key = ANF.tempId

val buildReverseCallGraph :
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t

val dfsFinishOrder :
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t ->
  AST.functionId ->
  SpecializationIdentity.FunctionSet.t ->
  AST.functionId list ->
  SpecializationIdentity.FunctionSet.t * AST.functionId list

val dfsCollectSCC :
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t ->
  AST.functionId ->
  SpecializationIdentity.FunctionSet.t ->
  SpecializationIdentity.FunctionSet.t ->
  SpecializationIdentity.FunctionSet.t * SpecializationIdentity.FunctionSet.t

val findSCCs :
  SpecializationIdentity.FunctionSet.t ->
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t list

val renameAtom : ANF.tempId TempMap.t -> ANF.atom -> ANF.atom
val renameCExpr : ANF.tempId TempMap.t -> ANF.cExpr -> ANF.cExpr

val isSimpleExternalCExpr : ANF.cExpr -> bool
val isScalarRawReadExternalCExpr : ANF.cExpr -> bool
val isScalarRawReadReturnType : AST.semanticType -> bool
