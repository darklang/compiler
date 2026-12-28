val prettyPrintCanonicalBufferKind : MemoryModel.canonicalBufferKind -> string
val formatANF : ANF.program -> string
val formatANFFunction : string FunctionIdMap.t -> ANF.functionDef -> string

val formatSSAFunctions :
  string FunctionIdMap.t -> SSAANF.functionDef list -> string

val formatANFDump : string option -> bool -> ANF.program -> string

val formatSSADump :
  string FunctionIdMap.t ->
  string option ->
  bool ->
  SSAANF.functionDef list ->
  string
