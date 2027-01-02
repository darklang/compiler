(* SSAEscapeAnalysis.mli - Scalar replacement and unique fixed-block reuse on SSA ANF. *)
(* Include aliases and reject escapes through block arguments and returns. *)
val hasOnlyLocalAggregateUses : SSAANF.functionDef -> ANF.tempId -> bool

val splitAggregateLoops :
  TypeRegistries.typeRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  AST.functionId StringOrder.Map.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list

val reuseRecordParameter :
  TypeRegistries.typeRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  SSAANF.functionDef ->
  ANF.typedParam ->
  SSAANF.functionDef option
(** Build a guarded version for a consuming entry, when the parameter reaches a
    compatible constructor without a surviving alias or borrow. *)

val optimizeFunction :
  TypeRegistries.typeRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  SSAANF.functionDef ->
  SSAANF.functionDef
