(* ControlFlowDominators.mli - Compute immediate dominators for SSA and MIR. *)
module Make (LM : Map.S) : sig
  (* Only reachable non-entry blocks have an immediate dominator. *)
  val compute :
    entry:LM.key ->
    successors:('block -> LM.key list) ->
    'block LM.t ->
    LM.key list LM.t ->
    LM.key LM.t

  val tree : LM.key LM.t -> LM.key list LM.t
end
