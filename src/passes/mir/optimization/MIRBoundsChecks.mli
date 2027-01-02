(* MIRBoundsChecks.mli - Lower bounds checks and adjacent equalities to unsigned comparisons. *)

val apply : firstFree:int Lazy.t -> MIR.cfg -> MIR.cfg * bool
