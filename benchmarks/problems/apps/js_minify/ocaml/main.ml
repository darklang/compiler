(* Tokenize flat JavaScript functions, fold products and shorten names. *)
let checksum text =
  String.fold_left
    (fun sum c -> ((sum * 131) + Char.code c) mod 1000000007)
    0 text

module Names = Map.Make (String)

let lex line =
  let n = String.length line in
  let word = function
    | '0' .. '9' | 'a' .. 'z' | 'A' .. 'Z' | '_' -> true
    | _ -> false
  in
  let rec quoted i =
    match line.[i] with
    | '"' -> i + 1
    | '\\' -> quoted (i + 2)
    | _ -> quoted (i + 1)
  in
  let rec ident i = if i < n && word line.[i] then ident (i + 1) else i in
  let rec scan i =
    if i = n then []
    else
      let token stop = String.sub line i (stop - i) :: scan stop in
      match line.[i] with
      | '/' when i + 1 < n && line.[i + 1] = '/' -> []
      | '"' -> token (quoted (i + 1))
      | '=' | '*' | '+' | '}' -> token (i + 1)
      | c when word c -> token (ident i)
      | _ -> scan (i + 1)
  in
  scan 0

let () =
  let env = ref Names.empty and next = ref 0 and out = Buffer.create 1024 in
  let bind name =
    let short = String.make 1 (Char.chr (97 + !next)) in
    incr next;
    env := Names.add name short !env;
    short
  in
  let expr tokens =
    List.map (fun t -> Option.value (Names.find_opt t !env) ~default:t) tokens
    |> String.concat ""
  in
  let statement line =
    match lex line with
    | [] -> ()
    | "function" :: name :: args ->
        next := 0;
        env := Names.empty;
        Printf.bprintf out "function %s(%s){" name
          (String.concat "," (List.map bind args))
    | [ "const"; name; "="; a; "*"; b ]
      when Option.is_some (int_of_string_opt a)
           && Option.is_some (int_of_string_opt b) ->
        env :=
          Names.add name
            (string_of_int (int_of_string a * int_of_string b))
            !env
    | "const" :: name :: "=" :: tokens ->
        let value = expr tokens in
        Printf.bprintf out "const %s=%s;" (bind name) value
    | "return" :: tokens -> Printf.bprintf out "return %s" (expr tokens)
    | [ "}" ] -> Buffer.add_char out '}'
    | _ -> invalid_arg line
  in
  List.iter statement (String.split_on_char '\n' Sys.argv.(1));
  Printf.printf "%d %d\n" (Buffer.length out) (checksum (Buffer.contents out))
