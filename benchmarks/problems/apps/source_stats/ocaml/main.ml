(* Classify source lines, carrying block-comment state across line breaks. *)
module Languages = Map.Make (String)

type mode = Plain | Block | Quote of char

let scan python block text =
  let n = String.length text in
  let rec loop i mode code comment =
    if i >= n then (mode = Block, if code then 1 else if comment then 2 else 3)
    else
      let next c = i + 1 < n && text.[i + 1] = c in
      match (mode, text.[i]) with
      | Block, '*' when next '/' -> loop (i + 2) Plain code true
      | Block, _ -> loop (i + 1) Block code true
      | Quote _, '\\' -> loop (i + 2) mode true comment
      | Quote q, c -> loop (i + 1) (if c = q then Plain else mode) true comment
      | Plain, (' ' | '\t') -> loop (i + 1) Plain code comment
      | Plain, '#' when python -> (false, if code then 1 else 2)
      | Plain, '/' when (not python) && next '/' ->
          (false, if code then 1 else 2)
      | Plain, '/' when (not python) && next '*' -> loop (i + 2) Block code true
      | Plain, (('"' | '\'') as c) -> loop (i + 1) (Quote c) true comment
      | Plain, _ -> loop (i + 1) Plain true comment
  in
  loop 0 (if block then Block else Plain) false block

let rec files totals = function
  | [] -> totals
  | path :: lines ->
      let language =
        match Filename.extension path with
        | ".py" -> "Python"
        | ".rs" -> "Rust"
        | ".js" -> "JavaScript"
        | _ -> invalid_arg path
      in
      let counts =
        match Languages.find_opt language totals with
        | Some c -> c
        | None -> Array.make 4 0
      in
      counts.(0) <- counts.(0) + 1;
      let rec consume block = function
        | [] -> []
        | "@@" :: rest -> rest
        | line :: rest ->
            let block, kind = scan (language = "Python") block line in
            counts.(kind) <- counts.(kind) + 1;
            consume block rest
      in
      files (Languages.add language counts totals) (consume false lines)

let () =
  files Languages.empty (String.split_on_char '\n' Sys.argv.(1))
  |> Languages.bindings
  |> List.map (fun (key, c) ->
      String.concat "," (key :: List.map string_of_int (Array.to_list c)))
  |> String.concat ";" |> print_endline
