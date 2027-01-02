(* SSATraversal.mli - Local proofs for eliminating intermediate traversals. *)
val producer :
  SSAANF.functionDef ->
  (ANF.cExpr -> 'a option) ->
  ANF.atom ->
  ANF.atom list ->
  ('a * ANF.tempId list) option

val expandPrimitive :
  SSAANF.functionDef FunctionIdMap.t -> ANF.cExpr -> ANF.cExpr

type edits = (ANF.tempId * ANF.cExpr) list ANFConstants.TempMap.t

val rewriteBlock : edits -> SSAANF.block -> SSAANF.block

val rewriteTypes :
  edits ->
  AST.semanticType ANFConstants.TempMap.t ->
  AST.semanticType ANFConstants.TempMap.t
