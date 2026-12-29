(* Keep package call-site selections separate from the rendered source syntax. *)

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

let prefix = "__HostedTrait.__call"
let targetPrefix = "__hostedMethod_"
let instancePrefix = "__hostedInstance_"

let marker index = prefix ^ string_of_int index
let isMarker name = String.starts_with ~prefix name

let isInternalName segments =
  List.exists
    (fun part ->
      part = "__HostedTrait"
      || String.starts_with ~prefix:targetPrefix part
      || String.starts_with ~prefix:instancePrefix part)
    segments

let moduleStem location =
  match String.rindex_opt location '.' with
  | None -> ""
  | Some separator -> String.sub location 0 (separator + 1)

let targetName location hash =
  let suffix = Buffer.create (2 * String.length hash) in
  String.iter
    (fun byte -> Buffer.add_string suffix (Printf.sprintf "%02x" (Char.code byte)))
    hash;
  moduleStem location ^ targetPrefix ^ Buffer.contents suffix

let instanceName location identity =
  moduleStem location ^ instancePrefix
  ^ Digestif.SHA256.(to_hex (digest_string identity))
