(* MIRBoundsChecks.mli - Lower paired signed bounds comparisons to one unsigned comparison. *)

val apply : MIR.cfg -> MIR.cfg * bool
