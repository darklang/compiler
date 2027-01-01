(* ARM64 emission of reference-count updates and payload destruction. *)
type collectionTraversal = {
  tag : Symbolic.reg;
  node : Symbolic.reg;
  size : Symbolic.reg;
  save : Symbolic.instr list;
  restore : Symbolic.instr list;
}

val collectionTraversal : Symbolic.instr list -> collectionTraversal
val pushChild : Symbolic.reg -> Symbolic.instr list
val popChild : Symbolic.instr

val decrementCount :
  doneLabel:string ->
  addr:Symbolic.reg ->
  count:Symbolic.reg ->
  int ->
  Symbolic.instr list

val decrementCollectionPayload :
  doneLabel:string ->
  helperLabel:string ->
  addr:Symbolic.reg ->
  count:Symbolic.reg ->
  int ->
  Symbolic.instr list

val callTaggedRetain : string -> Symbolic.reg -> Symbolic.instr list

val emitRefCountInc :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.reg ->
  int ->
  LIR.rcKind ->
  (Symbolic.instr list, string) result

val emitRefCountDec :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.reg ->
  int ->
  LIR.rcKind ->
  MemoryModel.rcMetadata option ->
  (Symbolic.instr list, string) result

val emitGenericDestroy :
  ARM64CodeGenTypes.codeGenContext ->
  int ->
  MemoryModel.rcReleasePlan ->
  (Symbolic.instr list, string) result

val emitRefCountIncString :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.operand ->
  (Symbolic.instr list, string) result

val emitRefCountDecString :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.operand ->
  (Symbolic.instr list, string) result

val emitRefCountIncInt :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.operand ->
  (Symbolic.instr list, string) result

val emitRefCountDecInt :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.operand ->
  (Symbolic.instr list, string) result

val emitRecycleFixedBlock :
  ARM64CodeGenTypes.codeGenContext ->
  LIR.reg ->
  int ->
  (Symbolic.instr list, string) result
