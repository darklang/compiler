(* Peephole.mli - Register-use checks and local rewrites on symbolic ARM64. *)
val frameIndependent : Symbolic.instr -> bool
val peepholeOptimize : Symbolic.instr list -> Symbolic.instr list
