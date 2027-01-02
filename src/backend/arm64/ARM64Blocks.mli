val convertTerminator :
  string ->
  string option ->
  LIR.terminator ->
  (Symbolic.instr list, string) result

val convertBlock :
  ARM64CodeGenTypes.codeGenContext ->
  string ->
  LIR.basicBlock option ->
  LIR.basicBlock ->
  (Symbolic.instr list, string) result

(* Returns the instructions before the prologue and the framed body. *)
val convertCFG :
  allowEarlyReturn:bool ->
  ARM64CodeGenTypes.codeGenContext ->
  string ->
  LIR.cfg ->
  (Symbolic.instr list * Symbolic.instr list, string) result
