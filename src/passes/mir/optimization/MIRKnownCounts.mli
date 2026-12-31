(* Physical reference counts on SSA allocation identities, after RC insertion. *)
type storage
type summaries

val initialize :
  storage FunctionIdMap.t -> CallGraphSchedule.component list -> summaries

val freshStorage : summaries -> AST.functionId -> storage option

val optimizeBatch :
  summaries -> MIR.functionDef list -> MIR.functionDef list * summaries
