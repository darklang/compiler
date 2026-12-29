(* Backend_Arm64_CodeGen.mli - Assemble planned function and runtime-helper instruction chunks. *)
type generatedProgram
type library

val prepareLibrary :
  ARM64.targetConfig ->
  ARM64CodeGenTypes.codeGenOptions ->
  MemoryModel.rcSumShapeRegistry ->
  LIR.recordRegistry ->
  SpecializationIdentity.FunctionSet.t FunctionIdMap.t ->
  ARM64CalleeClobbers.writes FunctionIdMap.t ->
  LIR.functionDef list ->
  CompilationWork.t option ->
  library

val preparedChunks : generatedProgram -> ARM64_Encoding.preparedChunk list
val generatedProgramFunctionNames : generatedProgram -> StringOrder.Set.t
val generatedProgramInstructions : generatedProgram -> Symbolic.instr list

val generateWithPlan :
  ?libraries:library list ->
  ?work:CompilationWork.t * string ->
  ARM64.targetConfig ->
  ARM64CodeGenTypes.codeGenOptions ->
  MemoryModel.rcSumShapeRegistry option ->
  ARM64CalleeClobbers.writes FunctionIdMap.t option ->
  CodegenProfile.t option ->
  (string -> float -> unit) option ->
  LIR.program ->
  (generatedProgram, string) result

val generateARM64WithOptions :
  ARM64.targetConfig ->
  ARM64CodeGenTypes.codeGenOptions ->
  LIR.program ->
  (generatedProgram, string) result

val generateARM64 :
  ARM64.targetConfig -> LIR.program -> (generatedProgram, string) result
