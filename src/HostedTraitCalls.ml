(* Keep package call-site selections separate from the rendered source syntax. *)

type target = { hash : string; location : string option }

type methodCall = {
  marker : string;
  methodName : string;
  target : target;
  targetName : string;
  caller : string;
}

let prefix = "__HostedTrait.__call"
let targetPrefix = "__hostedMethod_"

let marker index = prefix ^ string_of_int index
let isMarker name = String.starts_with ~prefix name

let isInternalName segments =
  List.exists
    (fun part ->
      part = "__HostedTrait" || String.starts_with ~prefix:targetPrefix part)
    segments

let targetName location hash =
  let stem =
    match String.rindex_opt location '.' with
    | None -> ""
    | Some separator -> String.sub location 0 (separator + 1)
  in
  let suffix = Buffer.create (2 * String.length hash) in
  String.iter
    (fun byte -> Buffer.add_string suffix (Printf.sprintf "%02x" (Char.code byte)))
    hash;
  stem ^ targetPrefix ^ Buffer.contents suffix
