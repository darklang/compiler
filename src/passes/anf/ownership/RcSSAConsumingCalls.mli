(* RcSSAConsumingCalls.mli - Infer demand for collection ownership over typed SSA edges. *)
type target = { worker : AST.functionId; signature : OwnedIR.callSignature }

type plan = {
  targets : target FunctionIdMap.t;
  contracts : OwnedIR.callSignature FunctionIdMap.t;
  workers : (AST.functionId * RcValueFacts.TempSet.t * SSAANF.functionDef) list;
}

val plan :
  isListUpdate:(string -> bool) ->
  TypeRegistries.functionRegistry ->
  SSAANF.functionDef list ->
  plan

val eligibleCollection : AST.semanticType -> bool
val listType : AST.semanticType -> bool
val checkedListResult : AST.semanticType -> bool

val transferable : SSAANF.functionDef -> RcValueFacts.TempSet.t
(** Values that can be transferred without crossing a raw storage or unknown
    primitive boundary. This includes aliases and block parameters. *)
