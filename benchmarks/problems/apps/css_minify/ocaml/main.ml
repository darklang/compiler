(* Compact colors and box spacing before merging adjacent CSS rules. *)
let checksum text =
  String.fold_left
    (fun sum c -> ((sum * 131) + Char.code c) mod 1000000007)
    0 text

let parts c s =
  String.split_on_char c s |> List.map String.trim |> List.filter (( <> ) "")

let compact decl =
  match parts ':' decl with
  | [ key; value ] ->
      let value =
        match key with
        | "color" | "background-color" ->
            let v = String.lowercase_ascii value in
            if
              String.length v = 7
              && v.[0] = '#'
              && v.[1] = v.[2]
              && v.[3] = v.[4]
              && v.[5] = v.[6]
            then Printf.sprintf "#%c%c%c" v.[1] v.[3] v.[5]
            else v
        | "margin" | "padding" ->
            let sides =
              parts ' ' value |> List.map (function "0px" -> "0" | s -> s)
            in
            (match sides with
              | [ a; b; c; d ] when b = d ->
                  if a <> c then [ a; b; c ]
                  else if a <> b then [ a; b ]
                  else [ a ]
              | _ -> sides)
            |> String.concat " "
        | _ -> value
      in
      key ^ ":" ^ value
  | _ -> invalid_arg decl

let add rules block =
  let block =
    match String.split_on_char '/' block |> List.rev with
    | s :: _ -> s
    | _ -> invalid_arg "rule"
  in
  match parts '{' block with
  | [ head; body ] -> (
      let selectors =
        parts ',' head
        |> List.map (fun s -> parts '>' s |> String.concat ">")
        |> String.concat ","
      in
      let declarations =
        parts ';' body |> List.map compact |> String.concat ";"
      in
      match rules with
      | (prev, d) :: rest when d = declarations ->
          (prev ^ "," ^ selectors, d) :: rest
      | _ -> (selectors, declarations) :: rules)
  | _ -> invalid_arg block

let () =
  let rules = List.fold_left add [] (parts '}' Sys.argv.(1)) in
  let output =
    List.rev_map (fun (s, d) -> s ^ "{" ^ d ^ "}") rules |> String.concat ""
  in
  Printf.printf "%d %d\n" (List.length rules) (checksum output)
