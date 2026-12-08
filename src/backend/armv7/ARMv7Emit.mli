(* ARMv7Emit.mli - Write a static 32-bit ARM Linux ELF from ARM64 symbolic code. *)
val emitBinary : Symbolic.instr list -> (bytes, string) result
