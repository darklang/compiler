(* RcSSAListCalls.mli - Plan consuming entries for checked list updates. *)
type plan = {
  targets : AST.functionId FunctionIdMap.t;
  contracts : OwnedIR.callSignature FunctionIdMap.t;
  workers : (AST.functionId * ANF.tempId * SSAANF.functionDef) list;
}

val plan : TypeRegistries.functionRegistry -> SSAANF.functionDef list -> plan

val directUses : SSAANF.functionDef -> RcValueFacts.TempSet.t
(** Limit this convention to direct uses. A value passed through a join,
    captured, projected or stored stays on the borrowing convention. *)
