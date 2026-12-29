(* X64PopCount.mli - x64 hardware and portable population-count emission. *)

val inPlace : X86_64.reg -> X86_64.reg -> X86_64.reg -> X86_64.instr list
val emitLir : LIR.reg -> LIR.reg -> (X86_64.instr list, string) result
val withProbe : X86_64.instr list -> X86_64.instr list
