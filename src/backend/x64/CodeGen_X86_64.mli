(* [profile] is the directory a profiled executable writes its profile to
   (--profile); none builds an ordinary executable. *)
val translateProgram :
  ?profile:string -> LIR.program -> bool -> (X86_64.instr list, string) result
