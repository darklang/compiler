(* RcSSAValueLiveness.mli - Compute operation and edge liveness for SSA ownership cleanup. *)
type facts = {
  atEntry : RcValueFacts.TempSet.t SSAANF.LabelMap.t;
  atTerminator : RcValueFacts.TempSet.t SSAANF.LabelMap.t;
  afterDefinition : RcValueFacts.TempSet.t RcTypeFacts.TempMap.t;
}

val analyze : ?owned:RcValueFacts.TempSet.t -> SSAANF.functionDef -> facts
