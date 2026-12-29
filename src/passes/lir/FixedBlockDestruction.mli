(* FixedBlockDestruction.mli - Build shared LIR for outlined last-owner cleanup. *)

val makeFunction :
  string -> int -> MemoryModel.rcReleasePlan -> LIR.functionDef option
