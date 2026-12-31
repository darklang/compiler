(* Inline nonempty list projections after ownership has been elaborated. *)
val borrowedHead :
  TypeRegistries.functionRegistry -> ANF.cExpr -> ANF.tempId option

val optimize :
  compiledApart:(AST.functionId -> bool) ->
  contracts:OwnedIR.callSignature FunctionIdMap.t ->
  TypeRegistries.functionIdRegistry ->
  TypeRegistries.functionRegistry ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
