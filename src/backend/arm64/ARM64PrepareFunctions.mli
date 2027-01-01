(* ARM64PrepareFunctions.mli - Attach target planning facts and outline expensive release operations. *)
val planCodegenFacts :
  MemoryPlanning.releaseTypes -> LIR.functionDef list -> LIR.functionDef list

val attachARM64CodegenFactsToFunctions :
  LIR.functionDef list -> LIR.functionDef list

val prepareForAllocation :
  (string -> float -> unit) option ->
  MemoryPlanning.releaseTypes ->
  LIR.functionDef list ->
  LIR.functionDef list

val prepareARM64FunctionsForAllocation :
  LIR.functionDef list -> LIR.functionDef list

val prepareARM64Program : LIR.program -> LIR.program
