(* CompilationMemo.ml - Typed, owner-scoped memo tables for immutable compiler products. *)
type ('key, 'value) t = {
  lookup : 'key -> 'value option;
  add : 'key -> 'value -> unit;
  reset : unit -> unit;
  size : unit -> int;
  mutable hits : int;
  mutable misses : int;
  mutable disposed : bool;
}

let create (type key) ~hash ~equal =
  let module Table = Hashtbl.Make (struct
    type t = key

    let hash = hash
    let equal = equal
  end) in
  let table = Table.create 16 in
  {
    lookup = Table.find_opt table;
    add = Table.add table;
    reset = (fun () -> Table.reset table);
    size = (fun () -> Table.length table);
    hits = 0;
    misses = 0;
    disposed = false;
  }

let getOrCompute table key compute =
  if table.disposed then compute ()
  else
    match table.lookup key with
    | Some value ->
        table.hits <- table.hits + 1;
        value
    | None ->
        table.misses <- table.misses + 1;
        let value = compute () in
        table.add key value;
        value

let hits table = table.hits
let misses table = table.misses
let count table = table.size ()

let dispose table =
  table.disposed <- true;
  table.reset ()
