(* RcSSAConsumingCalls.mli - Infer demand for ownership over typed SSA edges. *)
type target = { worker : AST.functionId; signature : OwnedIR.callSignature }

type plan = {
  targets : target FunctionIdMap.t;
  contracts : OwnedIR.callSignature FunctionIdMap.t;
  workers : (AST.functionId * RcValueFacts.TempSet.t * SSAANF.functionDef) list;
}

val maxWorkerSize : int

val workerSize : SSAANF.functionDef -> int
(** Count blocks and operations for consuming and exclusive variants. *)

val plan :
  reuseBlocks:bool ->
  isListUpdate:(string -> bool) ->
  RcTypeFacts.typeContext ->
  SSAANF.functionDef list ->
  plan

val transferRepresentation : AST.semanticType -> bool
(** Representation check for the final balance pass, after the typed pass has
    proved destruction safety. *)

val projectionOwnerType : RcTypeFacts.typeContext -> AST.semanticType -> bool
val eligibleTransfer : RcTypeFacts.typeContext -> AST.semanticType -> bool
val eligibleCollection : RcTypeFacts.typeContext -> AST.semanticType -> bool
val listType : RcTypeFacts.typeContext -> AST.semanticType -> bool
val checkedListResult : RcTypeFacts.typeContext -> AST.semanticType -> bool
val scalarList : SSAANF.functionDef -> ANF.tempId -> bool

val scalarListTest : SSAANF.functionDef -> ANF.cExpr -> bool
(** A scalar list compared with the empty sentinel, without exposing storage. *)

val transferTypes : SSAANF.functionDef -> AST.semanticType RcTypeFacts.TempMap.t
(** Recover the nominal type of boxed sums whose release uses a concrete tuple.
*)

val transferable :
  RcTypeFacts.typeContext -> SSAANF.functionDef -> RcValueFacts.TempSet.t
(** Values that can be transferred without crossing a raw storage or unknown
    primitive boundary. This includes aliases and block parameters. *)
