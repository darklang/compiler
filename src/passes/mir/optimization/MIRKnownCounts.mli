(* Physical reference counts on SSA allocation identities, after RC insertion. *)
type summaries

val readers : CallGraphSchedule.component list -> summaries

val optimizeBatch :
  summaries -> MIR.functionDef list -> MIR.functionDef list * summaries
