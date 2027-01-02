(* ARM64FloatLookup.mli - Recognize complete, side-effect-free lookup functions. *)
val lower : LIR.cfg -> Symbolic.instr list option
