(* BinaryOutput.mli - Select a validated target backend and assemble executable output. *)
val generateBinary :
  Platform.target ->
  int ->
  CompilerOptions.compilerOptions ->
  (unit -> float) ->
  CompilerOptions.passTimingRecorder option ->
  string ->
  string ->
  bool ->
  bool ->
  CodegenProfile.t option ->
  MemoryModel.rcSumShapeRegistry ->
  ARM64CalleeClobbers.writes FunctionIdMap.t ->
  LIR.program ->
  (bytes, string) result
