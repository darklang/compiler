(* SourceContracts.mli - Check public replacement contracts without checking discarded bodies. *)
type contract = string list * WrittenTypes.declaration * WrittenTypes.declaration

(* Value initializers need the environment of the complete selected program. *)
type phase = Signatures | Complete of WrittenChecking.environment

val check :
  phase ->
  sources:Validation.validatedSourceFile list ->
  contract list ->
  (unit, string) result
