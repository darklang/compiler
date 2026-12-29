(* Transform high-level SSA to typed MIR control-flow graphs. *)
val buildVariantRegistry :
  LoweringPrimitives.variantLookup -> MIR.variantRegistry

val buildRecordRegistry :
  (string * AST.semanticType) list StringOrder.Map.t -> MIR.recordRegistry

val convertBinOp : ANF.binOp -> MIR.binOp
val convertUnaryOp : ANF.unaryOp -> MIR.unaryOp
val convertCliOperation : ANF.cliOperation -> MIR.cliOperation
val tempToVReg : ANF.tempId -> MIR.vReg
val maxTempIdInAtom : ANF.atom -> int
val maxTempIdInCExpr : ANF.cExpr -> int
val isFloatAtom : MIR.IntSet.t -> ANF.atom -> bool

val cexprProducesFloat :
  MIR.IntSet.t -> AST.semanticType FunctionIdMap.t -> ANF.cExpr -> bool

val tryGetIntrinsicReturnType : string -> AST.semanticType option

val convertFunction :
  SSAANF.functionDef ->
  ANF.typeMap ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  AST.semanticType FunctionIdMap.t ->
  string FunctionIdMap.t ->
  (MIR.functionDef, string) result

val lowerFunctionsWithTrace :
  ?contracts:OwnedIR.callSignature FunctionIdMap.t ->
  ?afterTailCalls:(SSAANF.functionDef list -> SSAANF.functionDef list) ->
  (string -> float -> unit) option ->
  (MIR.variantRegistry * MIR.recordRegistry) option ->
  AST.loweredRecursiveMember FunctionIdMap.t ->
  bool ->
  SSAANF.functionDef list ->
  ANF.typeMap ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  LoweringPrimitives.variantLookup ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  (string * AST.semanticType) FunctionIdMap.t ->
  string FunctionIdMap.t ->
  ( MIR.functionDef list * MIR.variantRegistry * MIR.recordRegistry,
    string )
  result
