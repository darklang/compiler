val prettyPrintCanonicalBufferKind : MemoryModel.canonicalBufferKind -> string
val formatSSAFunctions :
  string FunctionIdMap.t -> SSAANF.functionDef list -> string

val formatSSADump :
  string FunctionIdMap.t ->
  string option ->
  bool ->
  SSAANF.functionDef list ->
  string
