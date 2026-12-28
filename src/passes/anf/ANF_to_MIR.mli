(* Transform ANF and SSA ANF to typed MIR control-flow graphs. *)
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
val maxTempIdInAExpr : ANF.aExpr -> int
val maxTempIdInFunction : ANF.functionDef -> int
val maxTempIdInProgram : ANF.program -> int
val isFloatAtom : MIR.IntSet.t -> ANF.atom -> bool

val cexprProducesFloat :
  MIR.IntSet.t -> AST.semanticType FunctionIdMap.t -> ANF.cExpr -> bool

val buildReturnTypeReg :
  ANF.functionDef list ->
  (string * AST.semanticType) FunctionIdMap.t ->
  AST.semanticType FunctionIdMap.t

val tryGetIntrinsicReturnType : string -> AST.semanticType option

val convertSSAANFFunction :
  SSAANF.functionDef ->
  ANF.typeMap ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  AST.semanticType FunctionIdMap.t ->
  string FunctionIdMap.t ->
  (MIR.functionDef, string) result

val convertANFFunction :
  ANF.functionDef ->
  ANF.typeMap ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  AST.semanticType FunctionIdMap.t ->
  string FunctionIdMap.t ->
  (MIR.functionDef, string) result

val toMIR :
  ANF.program ->
  ANF.typeMap ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  AST.semanticType ->
  LoweringPrimitives.variantLookup ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  (string * AST.semanticType) FunctionIdMap.t ->
  string FunctionIdMap.t ->
  (MIR.program, string) result

val toMIRSSAFunctionsOnlyWithTrace :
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
  AST.semanticType FunctionIdMap.t ->
  string FunctionIdMap.t ->
  ( MIR.functionDef list * MIR.variantRegistry * MIR.recordRegistry,
    string )
  result
