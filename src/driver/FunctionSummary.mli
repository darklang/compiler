(* FunctionSummary.mli - Direct-call facts produced by lowering each component. *)
[@@@warning "-30"]

type functionVersion = private {
  unitName : string;
  functionId : AST.functionId;
  target : Platform.target;
  options : CompilerOptions.compilerOptions;
  body : LIR.functionDef;
}

val functionVersion :
  string ->
  AST.functionId ->
  Platform.target ->
  CompilerOptions.compilerOptions ->
  LIR.functionDef ->
  functionVersion

val functionVersionEquals : functionVersion -> functionVersion -> bool

type functionSummary = {
  version : functionVersion option;
  purity : MIROptimizationFacts.puritySummary;
  constantReturn : (AST.semanticType * MIR.operand) option;
  returnFact : MIRKnownCounts.returnFact option;
  arm64Writes : ARM64CalleeClobbers.writes option;
  x64Writes : X64CalleeClobbers.writes option;
}

val unknownSummary : functionSummary
val functionSummaryEquals : functionSummary -> functionSummary -> bool

val mergeFunctionSummaries :
  functionSummary FunctionIdMap.t ->
  functionSummary FunctionIdMap.t ->
  functionSummary FunctionIdMap.t

val lirFunctionEquals : LIR.functionDef -> LIR.functionDef -> bool

val projectMirRegistryOverlay :
  MIR.variantRegistry * MIR.recordRegistry ->
  LoweringPrimitives.variantLookup ->
  (string * AST.semanticType) list StringOrder.Map.t ->
  MIR.variantRegistry * MIR.recordRegistry
