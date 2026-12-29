(* RefCountInsertion.mli - Legacy structured reference-count insertion for compiler-pass tests. *)
val insertRCInFunction :
  RcTypeFacts.typeContext ->
  ANF.functionDef ->
  ANF.varGen ->
  ANF.functionDef * ANF.varGen * AST.semanticType RcTypeFacts.TempMap.t

val verifyJoinInterfaces :
  RcTypeFacts.typeContext -> ANF.program -> (unit, string) result
