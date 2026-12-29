(* discover_selection.mli - Compute the declaration choices for a new upstream pin. *)
open Dark_compiler

val discover :
  roots:string list ->
  supplements:string list ->
  (string * SourceInventory.source) list ->
  ((string * SourceInventory.source) list, string) result
