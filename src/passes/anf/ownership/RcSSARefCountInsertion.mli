(* RcSSARefCountInsertion.mli - Insert ownership operations directly in SSA ANF blocks. *)
type selfTail =
  | Plain
  | RedirectTo of AST.functionId * RcReturnAnalysis.TempSet.t
      (** self tail calls handing on a borrowed value jump to this owning
          entry, which owns the given parameters *)
  | OwningEntry of AST.functionId
      (** the owning entry of this borrowing function: it is only jumped to, so
          it retains nothing on entry *)

val loopStateParams :
  RcTypeFacts.typeContext ->
  SSAANF.functionDef ->
  RcReturnAnalysis.TempSet.t * RcReturnAnalysis.TempSet.t
(** Owned state for the ordinary and optional owning entries. *)

val ownedParams :
  ?ownListWalks:bool ->
  RcTypeFacts.typeContext ->
  RcReturnAnalysis.TempSet.t ->
  SSAANF.functionDef ->
  RcReturnAnalysis.TempSet.t

val insertBlockLocal :
  ?ownListWalks:bool ->
  RcTypeFacts.typeContext ->
  RcReturnAnalysis.TempSet.t ->
  selfTail ->
  SSAANF.functionDef ->
  SSAANF.functionDef
