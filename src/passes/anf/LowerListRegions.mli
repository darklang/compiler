(* LowerListRegions.mli - Lower verified owned arrays and scalar joins to native ANF operations. *)
type lowerScalar =
  CheckedAST.expr ->
  ANF.varGen ->
  TypeRegistries.varEnv ->
  (LoweringCode.t * ANF.varGen, string) result

val releaseRuntimeSmall : ANF.atom -> ANF.cExpr

val lower :
  (string -> AST.functionId) ->
  lowerScalar ->
  TypeRegistries.varEnv ->
  ANF.varGen ->
  ListRegion.ownedRegion ->
  (LoweringCode.t * ANF.varGen, string) result
