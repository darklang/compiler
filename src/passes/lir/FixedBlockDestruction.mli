(* FixedBlockDestruction.mli - Build shared LIR for outlined last-owner cleanup. *)

(* [physicalRoot] selects an internal entry convention and keeps the field
   operations available for target instruction selection. *)
val makeFunction :
  ?physicalRoot:LIR.physReg ->
  string ->
  int ->
  MemoryModel.rcReleasePlan ->
  LIR.functionDef option
