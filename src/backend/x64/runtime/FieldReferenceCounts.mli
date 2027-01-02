val genRefCountDecGenericWithPlan :
  X64CodeGenTypes.funcCtx ->
  X86_64.reg ->
  int ->
  MemoryModel.rcReleasePlan option ->
  X86_64.instr list

val genRefCountDecGeneric :
  X64CodeGenTypes.funcCtx ->
  X86_64.reg ->
  int ->
  MemoryModel.rcMetadata option ->
  X86_64.instr list

val generateFreeHelper :
  bool ->
  LIR.recordRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  string ->
  int ->
  MemoryModel.rcReleasePlan ->
  X86_64.instr list

val genRefCountDecGenericOutlined :
  X64CodeGenTypes.funcCtx ->
  X86_64.reg ->
  int ->
  MemoryModel.rcReleasePlan option ->
  X86_64.instr list

val freeHelpersInFunctions :
  LIR.functionDef list ->
  (int * MemoryModel.rcReleasePlan) list ->
  MemoryModel.rcReleasePlan list ->
  (int * MemoryModel.rcReleasePlan) StringOrder.Map.t

val generateStreamRefCountDecHelper :
  X64CodeGenTypes.funcCtx -> X86_64.instr list

val generateRecursiveNominalRefCountDecHelper :
  bool ->
  LIR.recordRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  AST.semanticType ->
  X86_64.instr list

val recursiveReleaseTypesInFunctions :
  LIR.functionDef list -> MemoryPlanning.SemanticTypeSet.t

val genRefCountIncGeneric : X86_64.reg -> int -> X86_64.instr list

(* Link a fixed-size block into its size class, using a distinct scratch
   register for the old head, and account for its release. *)
val recycleFixedBlock :
  X64CodeGenTypes.funcCtx ->
  X86_64.reg ->
  X86_64.reg ->
  int ->
  X86_64.instr list

val emitRecycleFixedBlock :
  X64CodeGenTypes.funcCtx ->
  LIR.reg ->
  int ->
  (X86_64.instr list, string) result

val emitRefCountDecField :
  X64CodeGenTypes.funcCtx -> LIR.reg -> int -> MemoryModel.rcReleasePlan ->
  (X86_64.instr list, string) result
