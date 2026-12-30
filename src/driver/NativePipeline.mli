(* NativePipeline.mli - Compile direct-call components callee-first. *)
val compileMirToLir :
  MIRKnownCounts.summaries ->
  Platform.arch ->
  SpecializationIdentity.FunctionSet.t ->
  MIROptimizationFacts.puritySummary FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t ->
  (AST.semanticType * MIR.operand) FunctionIdMap.t ->
  int ->
  CompilerOptions.compilerOptions ->
  (unit -> float) ->
  CompilerOptions.passTimingRecorder option ->
  AST_to_SSA.registries ->
  string ->
  MIR.program ->
  ( LIR.functionDef list
    * (AST.semanticType * MIR.operand) FunctionIdMap.t
    * MIRKnownCounts.summaries,
    string )
  result

val allocateRegistersForFunction :
  Platform.arch ->
  CompilerOptions.passTimingRecorder option ->
  LIR.functionDef ->
  LIR.functionDef

val lowerToAllocatedLirWithKnownGroups :
  ?contracts:OwnedIR.callSignature FunctionIdMap.t ->
  ?afterTailCalls:(SSAANF.functionDef list -> SSAANF.functionDef list) ->
  FunctionSummary.functionSummary FunctionIdMap.t ->
  Platform.target ->
  int ->
  CompilerOptions.compilerOptions ->
  (unit -> float) ->
  CompilerOptions.passTimingRecorder option ->
  string ->
  (SSAANF.functionDef list * ANF.typeMap) list ->
  AST_to_SSA.registries ->
  (MIR.variantRegistry * MIR.recordRegistry) option ->
  (string * AST.semanticType) FunctionIdMap.t ->
  ( LIR.functionDef list * FunctionSummary.functionSummary FunctionIdMap.t,
    string )
  result

val lowerToAllocatedLirWithKnown :
  ?contracts:OwnedIR.callSignature FunctionIdMap.t ->
  FunctionSummary.functionSummary FunctionIdMap.t ->
  Platform.target ->
  int ->
  CompilerOptions.compilerOptions ->
  (unit -> float) ->
  CompilerOptions.passTimingRecorder option ->
  string ->
  SSAANF.functionDef list ->
  ANF.typeMap ->
  AST_to_SSA.registries ->
  (MIR.variantRegistry * MIR.recordRegistry) option ->
  (string * AST.semanticType) FunctionIdMap.t ->
  ( LIR.functionDef list * FunctionSummary.functionSummary FunctionIdMap.t,
    string )
  result
