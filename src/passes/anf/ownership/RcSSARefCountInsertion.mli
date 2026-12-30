(* RcSSARefCountInsertion.mli - Insert ownership operations directly in SSA ANF blocks. *)
type selfTail =
  | Plain
  | RedirectTo of AST.functionId * RcValueFacts.TempSet.t
      (** self tail calls handing on a borrowed value jump to this owning
          entry, which owns the given parameters *)
  | OwningEntry of AST.functionId
      (** the owning entry of this borrowing function: it is only jumped to, so
          it retains nothing on entry *)
  | ConsumingEntry of AST.functionId
      (** The consuming entry for this borrowing function. Its self calls use
          the direct call contract, including at a loop backedge. *)

val isListUpdate : string -> bool

val loopStateParams :
  RcTypeFacts.typeContext ->
  SSAANF.functionDef ->
  RcValueFacts.TempSet.t * RcValueFacts.TempSet.t
(** Owned state for the ordinary and optional owning entries. *)

val ownedParams :
  ?ownListWalks:bool ->
  RcTypeFacts.typeContext ->
  RcValueFacts.TempSet.t ->
  SSAANF.functionDef ->
  RcValueFacts.TempSet.t

val insertBlockLocal :
  ?ownListWalks:bool ->
  ?targets:RcSSAConsumingCalls.target FunctionIdMap.t ->
  RcTypeFacts.typeContext ->
  RcValueFacts.TempSet.t ->
  selfTail ->
  SSAANF.functionDef ->
  SSAANF.functionDef
