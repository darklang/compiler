(* RcCleanup.mli - Plan retain/release placement and preserve cleanup across tail calls. *)
type returnDec =
  ANF.tempId
  * AST.semanticType
  * MemoryModel.rcShape
  * MemoryModel.rcKind option
  * MemoryModel.rcMetadata option
  * bool

val createReturnDec :
  RcTypeFacts.typeContext ->
  ANF.tempId ->
  AST.semanticType ->
  MemoryModel.rcShape ->
  MemoryModel.rcKind option ->
  returnDec

val retainExprForShape :
  RcTypeFacts.typeContext ->
  ANF.tempId ->
  AST.semanticType ->
  MemoryModel.rcShape ->
  ANF.cExpr

val releaseExprForShape :
  ANF.tempId ->
  AST.semanticType ->
  MemoryModel.rcShape ->
  MemoryModel.rcKind option ->
  MemoryModel.rcMetadata option ->
  bool ->
  ANF.cExpr
