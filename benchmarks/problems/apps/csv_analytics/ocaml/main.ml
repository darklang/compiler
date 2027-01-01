(* Parse quoted complaint rows and group outcomes by borough and agency. *)
module Groups = Map.Make (String)

let csv line =
  let field = Buffer.create 16 in
  let flush acc =
    let s = Buffer.contents field in
    Buffer.clear field;
    s :: acc
  in
  let rec scan i quoted acc =
    if i = String.length line then List.rev (flush acc)
    else
      match line.[i] with
      | '"' when quoted && i + 1 < String.length line && line.[i + 1] = '"' ->
          Buffer.add_char field '"';
          scan (i + 2) true acc
      | '"' -> scan (i + 1) (not quoted) acc
      | ',' when not quoted -> scan (i + 1) false (flush acc)
      | c ->
          Buffer.add_char field c;
          scan (i + 1) quoted acc
  in
  scan 0 false []

let rec lookup services = function
  | [] -> invalid_arg "missing requests"
  | "" :: rest -> (services, rest)
  | line :: rest -> (
      match csv line with
      | [ kind; agency; target ] ->
          lookup (Groups.add kind (agency, int_of_string target) services) rest
      | _ -> invalid_arg "service")

let () =
  let services, rows =
    lookup Groups.empty (String.split_on_char '\n' Sys.argv.(1))
  in
  let add totals line =
    match csv line with
    | [ _; borough; kind; elapsed ] -> (
        match Groups.find_opt kind services with
        | None -> totals
        | Some (agency, target) ->
            let update old =
              let pending, on_time, late, total =
                Option.value old ~default:(0, 0, 0, 0)
              in
              if elapsed = "" then Some (pending + 1, on_time, late, total)
              else
                let h = int_of_string elapsed in
                if h <= target then Some (pending, on_time + 1, late, total + h)
                else Some (pending, on_time, late + 1, total + h)
            in
            Groups.update (borough ^ "/" ^ agency) update totals)
    | _ -> invalid_arg "request"
  in
  List.fold_left add Groups.empty rows
  |> Groups.bindings
  |> List.map (fun (key, (p, o, l, h)) ->
      Printf.sprintf "%s,%d,%d,%d,%d" key p o l h)
  |> String.concat ";" |> print_endline
