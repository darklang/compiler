val emitRandomInt64 :
  Platform.os ->
  X64CodeGenTypes.funcCtx ->
  LIR.reg ->
  (X86_64.instr list, string) result

val emitDateTimeNow :
  Platform.os ->
  X64CodeGenTypes.funcCtx ->
  LIR.reg ->
  (X86_64.instr list, string) result

val emitSleep :
  Platform.os ->
  X64CodeGenTypes.funcCtx ->
  int ->
  LIR.fReg ->
  (X86_64.instr list, string) result

val emitCliNative :
  Platform.os ->
  X64CodeGenTypes.funcCtx ->
  LIR.reg ->
  LIR.cliOperation ->
  LIR.operand list ->
  (X86_64.instr list, string) result
