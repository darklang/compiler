val translateTerminator :
  X64InstructionContext.comparisonContext option ->
  string ->
  string option ->
  LIR.terminator ->
  (X86_64.instr list, string) result

val translateBlocks :
  Platform.os ->
  X64CodeGenTypes.funcCtx ->
  string ->
  LIR.basicBlock list ->
  (X86_64.instr list, string) result
