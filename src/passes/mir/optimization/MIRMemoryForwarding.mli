(* MIRMemoryForwarding.mli - Optimize accesses to unescaped fresh heap words. *)
val apply : MIR.cfg -> MIR.cfg * bool
