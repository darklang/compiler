(* FunctionIdMap.ml - Persistent tables indexed by exact function identity. *)
module Ids = Map.Make (struct
  type t = AST.functionId

  let compare = AST.compareFunctionId
end)

type 'a t = 'a Ids.t

let empty = Ids.empty
let isEmpty = Ids.is_empty
let count = Ids.cardinal
let add = Ids.add
let remove = Ids.remove
let change = Ids.update
let tryFind = Ids.find_opt
let containsKey = Ids.mem

let find id entries =
  match tryFind id entries with
  | Some value -> value
  | None ->
      Crash.crash
        ("Required function identity " ^ AST.functionIdString id ^ " is absent")

let ofSeq = Ids.of_seq
let ofList = Ids.of_list
let ofArray entries = ofSeq (Array.to_seq entries)
let toSeq = Ids.to_seq
let toList = Ids.bindings
let keys entries = Seq.map fst (toSeq entries)
let values entries = Seq.map snd (toSeq entries)

let fold folder state entries =
  Ids.fold (fun id value state -> folder state id value) entries state

let iter = Ids.iter
let map = Ids.mapi
let filter = Ids.filter
let exists = Ids.exists
let forall = Ids.for_all
let merge baseEntries overlay = Ids.fold Ids.add overlay baseEntries

(* Every stage introducing or combining symbols must reject a second name
   for a number. Picking another number here would depend on input order. *)
let addName id name names =
  match tryFind id names with
  | None -> add id name names
  | Some existing when existing = name -> names
  | Some existing ->
      Crash.crash
        (Printf.sprintf "Function ID %s assigned to both '%s' and '%s'"
           (AST.functionIdString id) existing name)

let generatedIds names =
  let _, ids =
    Seq.fold_left
      (fun (names, ids) name ->
        let id = AST.generatedFunctionId name in
        (addName id name names, StringOrder.Map.add name id ids))
      (empty, StringOrder.Map.empty)
      names
  in
  ids
