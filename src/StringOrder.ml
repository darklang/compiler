(* StringOrder.ml - Native OCaml byte ordering for UTF-8 compiler names and keys. *)
type t = string

let compare = String.compare

module Map = Map.Make (String)
module Set = Set.Make (String)

let foldPrefix prefix step map init =
  Map.to_seq_from prefix map
  |> Seq.take_while (fun (key, _) -> String.starts_with ~prefix key)
  |> Seq.fold_left (fun state (key, value) -> step key value state) init
