(* RcSSAExclusiveFlow.mli - Forward must-analysis for exclusive SSA values. *)
val analyze :
  eligible:(AST.semanticType -> bool) ->
  initial:ANFEffects.TempSet.t ->
  SSAANF.functionDef ->
  (lastUse:(ANF.tempId -> ANFEffects.TempSet.t -> bool) ->
  ANFEffects.TempSet.t ->
  SSAANF.block ->
  ANFEffects.TempSet.t * 'a) ->
  'a SSAANF.LabelMap.t
(** A jump can move a live owner only once. A join keeps a value only if every
    incoming edge supplies it exclusively. The callback computes the outgoing
    owners and the result for that block. *)
