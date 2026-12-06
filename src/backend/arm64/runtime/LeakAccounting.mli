val generateLeakCounterInc :
  ARM64CodeGenTypes.codeGenContext -> Symbolic.instr list

val generateLeakCounterDec :
  ARM64CodeGenTypes.codeGenContext -> Symbolic.instr list

val generateLeakCheckReport :
  ARM64CodeGenTypes.codeGenContext -> Symbolic.instr list
