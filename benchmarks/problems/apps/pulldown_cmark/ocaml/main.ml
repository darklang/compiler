(* Convert release notes to HTML with inline links, strong text and code spans. *)
let checksum text =
  String.fold_left
    (fun sum c -> ((sum * 131) + Char.code c) mod 1000000007)
    0 text

let rec inline text =
  let out = Buffer.create 64 in
  let emit = Buffer.add_string out in
  let rec walk i =
    if i < String.length text then
      let c = text.[i] in
      match c with
      | '[' ->
          let label = String.index_from text (i + 1) ']' in
          let dest = String.index_from text (label + 2) ')' in
          Printf.bprintf out {|<a href="%s">%s</a>|}
            (String.sub text (label + 2) (dest - label - 2))
            (String.sub text (i + 1) (label - i - 1));
          walk (dest + 1)
      | '*' | '`' ->
          let tag, n = if c = '*' then ("strong", 2) else ("code", 1) in
          let stop = String.index_from text (i + n) c in
          Printf.bprintf out "<%s>%s</%s>" tag
            (inline (String.sub text (i + n) (stop - i - n)))
            tag;
          walk (stop + n)
      | _ ->
          (match c with
          | '&' -> emit "&amp;"
          | '<' -> emit "&lt;"
          | '>' -> emit "&gt;"
          | _ -> Buffer.add_char out c);
          walk (i + 1)
  in
  walk 0;
  Buffer.contents out

let render source =
  let out = Buffer.create (String.length source) and items = ref false in
  let close () =
    if !items then (
      Buffer.add_string out "</ul>\n";
      items := false)
  in
  List.iter
    (fun line ->
      let element tag n =
        Printf.bprintf out "<%s>%s</%s>\n" tag
          (inline (String.sub line n (String.length line - n)))
          tag
      in
      if String.starts_with ~prefix:"- " line then (
        if not !items then Buffer.add_string out "<ul>\n";
        items := true;
        element "li" 2)
      else (
        close ();
        if String.starts_with ~prefix:"## " line then element "h2" 3
        else if line <> "" then element "p" 0))
    (String.split_on_char '\n' source);
  close ();
  Buffer.contents out

let () =
  let source =
    List.init
      (int_of_string Sys.argv.(1))
      (fun i ->
        Printf.sprintf
          "## Release %d\n\n\
           Read **changes** & [notes](/docs/%d).\n\n\
           - Fix `a < b`\n\
           - Test **build** ✓"
          (i + 1) (i + 1))
    |> String.concat "\n\n"
  in
  Printf.printf "%d\n" (checksum (render source))
