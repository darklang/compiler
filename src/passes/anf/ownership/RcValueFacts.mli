(* Ownership facts shared by SSA return flow and reference-count insertion. *)
module TempSet = ANFEffects.TempSet

val tryOwnershipPreservingAliasSource : ANF.cExpr -> ANF.tempId option
val isBorrowingExpr : ANF.cExpr -> bool
