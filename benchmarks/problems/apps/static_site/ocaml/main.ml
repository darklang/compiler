(* Publish dated Markdown posts and an index in the runner's private directory. *)
let sample i =
  Printf.sprintf
    "2026-05-%02d\n\
     # Field notes %d: tides & trails\n\n\
     We followed the coast for %d km from the café.\n\n\
     ## At the crossing\n\
     The tide was < 1 m and the path was clear.\n\
     > Leave the gate as you found it.\n"
    ((i * 17 mod 28) + 1)
    i
    ((i mod 11) + 1)

let drop n s = String.sub s n (String.length s - n)

let parse source =
  match String.split_on_char '\n' source with
  | date :: heading :: body -> (date, drop 2 heading, body)
  | _ -> invalid_arg "invalid post"

let escape s =
  let b = Buffer.create (String.length s) in
  String.iter
    (function
      | '&' -> Buffer.add_string b "&amp;"
      | '<' -> Buffer.add_string b "&lt;"
      | '>' -> Buffer.add_string b "&gt;"
      | '"' -> Buffer.add_string b "&quot;"
      | '\'' -> Buffer.add_string b "&#x27;"
      | c -> Buffer.add_char b c)
    s;
  Buffer.contents b

let block s =
  if s = "" then ""
  else if String.starts_with ~prefix:"## " s then
    "<h2>" ^ escape (drop 3 s) ^ "</h2>\n"
  else if String.starts_with ~prefix:"> " s then
    "<blockquote>" ^ escape (drop 2 s) ^ "</blockquote>\n"
  else "<p>" ^ escape s ^ "</p>\n"

let publish name title body =
  let html =
    Printf.sprintf
      "<!doctype html>\n\
       <html lang=\"en\"><head><meta charset=\"utf-8\"><title>%s</title></head>\n\
       <body><h1>%s</h1>\n\
       %s</body></html>\n"
      title title body
  in
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_excl; Open_binary ]
    0o600 name (fun file -> output_string file html);
  String.fold_left (fun h c -> ((31 * h) + Char.code c) mod 1000000007) 0 html

let post i (date, title, body) =
  let name = Printf.sprintf "post-%d.html" (i + 1) and title = escape title in
  let stamp = "<time>" ^ escape date ^ "</time>" in
  let content = String.concat "" (List.map block body) in
  let hash =
    publish name title
      (stamp ^ "\n" ^ content ^ "<a href=\"index.html\">Journal</a>\n")
  in
  (Printf.sprintf "<li>%s <a href=\"%s\">%s</a></li>\n" stamp name title, hash)

let () =
  let posts =
    List.init (int_of_string Sys.argv.(1)) (fun i -> parse (sample (i + 1)))
    |> List.sort (fun a b -> compare b a)
  in
  let entries = List.mapi post posts in
  let index =
    publish "index.html" "Journal"
      ("<ol>\n" ^ String.concat "" (List.map fst entries) ^ "</ol>\n")
  in
  Printf.printf "%d\n"
    (List.fold_left (fun n (_, hash) -> n + hash) index entries)
