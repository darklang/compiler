(* SSAEscapeAnalysis.mli - Scalar replacement and unique fixed-block reuse on SSA ANF. *)
val scalarizeTupleLoops :
  AST.functionId StringOrder.Map.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list

val optimizeFunction :
  TypeRegistries.typeRegistry ->
  MemoryModel.rcSumShapeRegistry ->
  SSAANF.functionDef ->
  SSAANF.functionDef
