(* Merge ordered postings and rank weighted Boolean query results. *)
module Index = Map.Make (String)

type operation = Union | Intersect | Exclude

let postings index term = Option.value (Index.find_opt term index) ~default:[]
let words s = String.split_on_char ' ' s |> List.filter (( <> ) "")

let add index (doc, row) =
  let field weight index text =
    List.fold_left
      (fun index term ->
        let hits =
          match postings index term with
          | (d, s) :: rest when d = doc -> (d, s + weight) :: rest
          | hits -> (doc, weight) :: hits
        in
        Index.add term hits index)
      index (words text)
  in
  match String.split_on_char '\t' (String.lowercase_ascii row) with
  | [ title; body ] -> field 1 (field 3 index title) body
  | _ -> invalid_arg row

let rec merge op a b =
  match (a, b) with
  | [], _ -> if op = Union then b else []
  | _, [] -> if op = Intersect then [] else a
  | ((x, s) as l) :: xs, ((y, t) as r) :: ys ->
      if x = y then
        let tail = merge op xs ys in
        if op = Exclude then tail else (x, s + t) :: tail
      else if x > y then
        let tail = merge op xs b in
        if op = Intersect then tail else l :: tail
      else
        let tail = merge op a ys in
        if op = Union then r :: tail else tail

let query index q =
  let weighted term =
    let hits = postings index term in
    let factor = 10000 / (List.length hits + 1) in
    List.map (fun (d, s) -> (d, s * factor)) hits
  in
  let clause group =
    match words group with
    | [] -> []
    | first :: rest ->
        List.fold_left
          (fun acc term ->
            if term.[0] = '-' then
              merge Exclude acc
                (postings index (String.sub term 1 (String.length term - 1)))
            else merge Intersect acc (weighted term))
          (weighted first) rest
  in
  let hits =
    String.split_on_char '|' (String.lowercase_ascii q)
    |> List.map clause
    |> List.fold_left (merge Union) []
  in
  let best =
    List.sort (fun (x, s) (y, t) -> compare (-s, x) (-t, y)) hits
    |> List.take 5
    |> List.map (fun (d, s) -> Printf.sprintf "%d:%d" d s)
    |> String.concat ","
  in
  Printf.sprintf "%d[%s]" (List.length hits) best

let () =
  let index =
    String.split_on_char '\n' Sys.argv.(1)
    |> List.mapi (fun i s -> (i, s))
    |> List.fold_left add Index.empty
  in
  String.split_on_char ';' Sys.argv.(2)
  |> List.map (query index)
  |> String.concat ";" |> print_endline
