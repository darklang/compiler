(* Track imported and local bindings in declaration order. *)
let words text =
  let code =
    match String.index_opt text '#' with
    | None -> text
    | Some n -> String.sub text 0 n
  in
  String.map
    (function '(' | ')' | ',' | ':' | '+' | '*' | '\t' -> ' ' | c -> c)
    code
  |> String.split_on_char ' '
  |> List.filter (( <> ) "")

let () =
  let diagnostics = ref [] and imports = ref [] and locals = ref [] in
  let report line code name =
    diagnostics := Printf.sprintf "%d:%s:%s" line code name :: !diagnostics
  in
  let unused scope =
    List.iter
      (fun (name, (line, code, used)) ->
        if not !used then report line code name)
      (List.rev !scope)
  in
  let check i text =
    let line = i + 1 in
    let bind scope code name =
      scope := (name, (line, code, ref false)) :: !scope
    in
    let read name =
      if Option.is_none (int_of_string_opt name) then
        match List.assoc_opt name !locals with
        | Some (_, _, used) -> used := true
        | None -> (
            match List.assoc_opt name !imports with
            | Some (_, _, used) -> used := true
            | None -> report line "F821" name)
    in
    match words text with
    | [] -> ()
    | [ "import"; name ] | [ "from"; _; "import"; name ] ->
        bind imports "F401" name
    | "def" :: _ :: args ->
        unused locals;
        locals := [];
        List.iter (bind locals "ARG001") args
    | "return" :: expr -> List.iter read expr
    | name :: "=" :: expr ->
        List.iter read expr;
        bind locals "F841" name
    | _ -> invalid_arg text
  in
  List.iteri check (String.split_on_char '\n' Sys.argv.(1));
  unused locals;
  unused imports;
  print_endline (String.concat ";" (List.rev !diagnostics))
