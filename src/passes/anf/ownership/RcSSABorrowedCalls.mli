(* RcSSABorrowedCalls.mli - Keep projected lists borrowed for local reads. *)
val specialize :
  RcTypeFacts.typeContext ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
(** Infer projection-only entries from the specialized SSA before RC, then
    select them at non-escaping reads in the instrumented program. *)

val verify :
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  (unit, string) result
(** Validate the borrowing entries and their uses, including after TCO. *)
