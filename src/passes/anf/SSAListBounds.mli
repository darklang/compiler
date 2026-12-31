(* SSAListBounds.mli - Version indexed list loops whose updates preserve length. *)

val split :
  scanReads:bool ->
  TypeRegistries.functionIdRegistry ->
  string FunctionIdMap.t ->
  TypeRegistries.functionRegistry ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * SSAANF.functionDef list

val bind :
  ANF.cExpr ->
  AST.semanticType ->
  ANF.varGen * AST.semanticType ANFConstants.TempMap.t ->
  (ANF.tempId * ANF.cExpr)
  * (ANF.varGen * AST.semanticType ANFConstants.TempMap.t)

val guardedEntry :
  SSAANF.functionDef ->
  AST.functionId ->
  AST.functionId ->
  ANF.atom list ->
  ((ANF.tempId * ANF.cExpr) list * ANF.tempId) list ->
  ANF.varGen * AST.semanticType ANFConstants.TempMap.t ->
  SSAANF.functionDef
