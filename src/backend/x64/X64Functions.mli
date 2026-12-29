val translateFunction :
  ?os:Platform.os ->
  ?destructionHelper:bool ->
  bool ->
  int StringOrder.Map.t option ->
  LIR.recordRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  string FunctionIdMap.t ->
  LIR.functionDef ->
  (X86_64.instr list, string) result
