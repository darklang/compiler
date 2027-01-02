val dataLabel : string -> Symbolic.labelRef
val stringDataLabel : string -> Symbolic.labelRef
val floatDataLabel : float -> Symbolic.labelRef
val codeLabel : string -> Symbolic.labelRef
val loadCodeAddress : Symbolic.reg -> string -> Symbolic.instr list
val runtimeInstrs : ARM64.instr list -> Symbolic.instr list
val utf8Len : string -> int
val loadStringLiteralPointer : Symbolic.reg -> string -> Symbolic.instr list
(* [first] runs before the message and must keep X0 and X3. *)
val generateRuntimeErrorHelper :
  ?first:Symbolic.instr list -> ARM64.targetConfig -> Symbolic.instr list
val preparedHeapOverflowTrapBody : ARM64.targetConfig -> Symbolic.instr list

val generateHeapOverflowTrapBlock :
  Symbolic.instr list -> string -> Symbolic.instr list

val withHeapBoundsCheck :
  string -> Symbolic.instr list -> Symbolic.instr list -> Symbolic.instr list

val checkedBumpAllocReg :
  string -> Symbolic.reg -> Symbolic.reg -> Symbolic.instr list

val blockAllocLabel : string
val blockFreeLabel : string
val bufferRecycleLabel : string
type bufferGuard = NonNullBuffer | NullableBuffer | HeapBuffer

val retainBuffer :
  bufferGuard -> tagged:bool -> Symbolic.reg -> Symbolic.instr list

val releaseBuffer :
  bufferGuard ->
  tagged:bool ->
  Symbolic.reg ->
  count:Symbolic.reg ->
  Symbolic.instr list ->
  Symbolic.instr list

val generateBlockRoutines : ARM64.targetConfig -> Symbolic.instr list
