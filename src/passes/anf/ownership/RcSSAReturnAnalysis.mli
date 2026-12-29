(* RcSSAReturnAnalysis.mli - Track values that flow to a return across SSA block edges. *)
type facts = {
  atEntry : RcValueFacts.TempSet.t SSAANF.LabelMap.t;
  atTerminator : RcValueFacts.TempSet.t SSAANF.LabelMap.t;
  afterDefinition : RcValueFacts.TempSet.t RcTypeFacts.TempMap.t;
}

val analyze : SSAANF.functionDef -> facts
