(* SourceContracts.mli - Check public replacement contracts without checking discarded bodies. *)
type contract =
  string list * WrittenTypes.declaration * WrittenTypes.declaration

(* Value initializers need the environment of the complete selected program. *)
val check :
  WrittenChecking.environment -> contract list -> (unit, string) result

val failures :
  WrittenChecking.environment -> contract list -> (string * string) list
