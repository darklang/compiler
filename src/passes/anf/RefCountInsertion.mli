(* RefCountInsertion.mli - Pre-SSA ownership proofs and legacy structured RC test support. *)
val ownedLoopStateParams :
  ANF.functionDef -> RcReturnAnalysis.TempSet.t

val owningEntryParams :
  ANF.functionDef -> RcReturnAnalysis.TempSet.t

val insertRCInFunction :
  RcTypeFacts.typeContext ->
  ANF.functionDef ->
  ANF.varGen ->
  ANF.functionDef * ANF.varGen * AST.semanticType RcTypeFacts.TempMap.t

val verifyJoinInterfaces :
  RcTypeFacts.typeContext -> ANF.program -> (unit, string) result
