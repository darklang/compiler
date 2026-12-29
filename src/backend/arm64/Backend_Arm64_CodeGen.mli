(* Backend_Arm64_CodeGen.mli - Assemble planned function and runtime-helper instruction chunks. *)
type generatedProgram

val generatedProgramChunks : generatedProgram -> Symbolic.instr list list
val generatedProgramFunctionNames : generatedProgram -> StringOrder.Set.t
val generatedProgramInstructions : generatedProgram -> Symbolic.instr list

val generateWithPlan :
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
