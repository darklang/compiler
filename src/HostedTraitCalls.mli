(* Call-site method identities supplied by hosted package imports. *)

type target = { hash : string; location : string option }
type choice = Chosen of target | FromTypeParam of string

type methodCall = {
  marker : string;
  methodName : string;
  target : target;
  targetName : string;
  caller : string;
}

type boundMethod = {
  parameter : string;
  traitName : string;
  methodCall : methodCall;
}

type boundCall = { instance : string; bindings : boundMethod list }

val marker : int -> string
val isMarker : string -> bool
val isInternalName : string list -> bool
val targetName : string -> string -> string
val instanceName : string -> string -> string
