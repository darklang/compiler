(* ARMv7Translate.mli - Lower ARM64 symbolic instructions to A32. *)
val rf : int
val flags : int
val slot : Symbolic.reg -> int
val spReg : int
val udivLabel : string
val sdivLabel : string
val clockLabel : string
val intToFloatLabel : string
val floatToIntLabel : string
val stackFaultLabel : string
val shiftLeft : int -> int -> int -> int -> ARMv7.item list
val shiftRight : arithmetic:bool -> int -> int -> int -> int -> ARMv7.item list
val branchTarget : int -> string

val compareAndBranch :
  Symbolic.instr -> Symbolic.condition -> string -> ARMv7.item list

val translate :
  data:(Symbolic.dataRef -> ARMv7.target) ->
  word:int ->
  x8:int option ->
  Symbolic.instr ->
  (ARMv7.item list, string) result
