(* Call-site method identities supplied by hosted package imports. *)

type target = { hash : string; location : string option }

type methodCall = {
  marker : string;
  methodName : string;
  target : target;
  targetName : string;
  caller : string;
}

val marker : int -> string
val isMarker : string -> bool
val isInternalName : string list -> bool
val targetName : string -> string -> string
