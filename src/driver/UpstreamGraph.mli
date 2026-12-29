(* UpstreamGraph.mli - Pinned source references and live dependency propagation. *)
type t

(* Only pinning walks upstream bodies to discover edges. *)
val build : (string * SourceInventory.source) list -> t
val encode : revision:string -> t -> string
val decode : string -> (t, string) result

type dependencies

val prepare :
  t ->
  imports:SourceSelection.node list ->
  providers:SourceSelection.node list ->
  (dependencies * string StringOrder.Map.t, string) result

val withChecked :
  dependencies -> StringOrder.Set.t StringOrder.Map.t -> dependencies

(* Return each unavailable declaration with its immediate cause. *)
val close : dependencies -> string StringOrder.Map.t -> string StringOrder.Map.t
