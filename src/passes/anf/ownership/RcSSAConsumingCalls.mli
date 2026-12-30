(* RcSSAConsumingCalls.mli - Plan consuming entries for collection updates. *)
type target = { worker : AST.functionId; consumedIndex : int }

type plan = {
  targets : target FunctionIdMap.t;
  contracts : OwnedIR.callSignature FunctionIdMap.t;
  workers : (AST.functionId * ANF.tempId * SSAANF.functionDef) list;
}

val plan : TypeRegistries.functionRegistry -> SSAANF.functionDef list -> plan
val eligibleCollection : AST.semanticType -> bool

val directUses : SSAANF.functionDef -> RcValueFacts.TempSet.t
(** Limit this convention to direct uses. A value passed through a join,
    captured, projected or stored stays on the borrowing convention. *)
