(* FuseOwnershipListCalls.mli - Inline selected List<Int64> boundaries before region extraction. *)
type fusionResult = {
  functions : CheckedAST.functionDef list;
  fusedSites : LowerOwnershipVariants.SiteSet.t;
}

val fuse :
  TypeRegistries.functionIdRegistry ->
  TypeRegistries.functionNameRegistry ->
  ('leaf, 'id) MaterializeOwnershipVariants.plan ->
  CheckedAST.functionDef list ->
  fusionResult
