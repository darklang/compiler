(* Physical reference counts on SSA allocation identities, after RC insertion. *)
type returnFact
type summaries

val initialize :
  returnFact FunctionIdMap.t -> CallGraphSchedule.component list -> summaries

val returnFact : summaries -> AST.functionId -> returnFact option

val optimizeBatch :
  summaries -> MIR.functionDef list -> MIR.functionDef list * summaries
