(* Upstream test lists affect compilation grouping only. *)
type t

val load : string -> t
val contains : t -> string -> bool
val removePassing : t -> string list -> unit
