(* RcSSAValueLiveness.mli - Compute operation and edge liveness for SSA ownership cleanup. *)
type facts = {
  atEntry : RcValueFacts.TempSet.t SSAANF.LabelMap.t;
  atTerminator : RcValueFacts.TempSet.t SSAANF.LabelMap.t;
  afterDefinition : RcValueFacts.TempSet.t RcTypeFacts.TempMap.t;
}

val analyze : SSAANF.functionDef -> facts
