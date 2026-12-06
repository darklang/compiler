(* ProfiledFns.ml - Which compiled fns a --profile build counts, and their rows' names. *)

type fnKind = Package | Builtin | Lambda
type fnInfo = { name : string; kind : fnKind }

(* The fns that block for a whole line, key or stream of stdin, and the
   input name of the slice that starts when they return. *)
let inputReaders =
  [
    ("Darklang.Stdlib.Cli.__Stdin.__readLine", "line");
    ("Darklang.Stdlib.Cli.__Stdin.__readKey", "key");
    ("Darklang.Stdlib.Cli.__Stdin.__readAll", "input");
    ("Darklang.Stdlib.Cli.__Stdin.__readExactly", "input");
  ]

(* Synthetic fns the compiler wraps around the program. *)
let excluded =
  [ "_start"; "__dark_compiler_program_entry"; "darkcArguments"; "darkcExit" ]

let isProfiled name = not (List.mem name excluded)

let kindOf name =
  let last =
    match String.rindex_opt name '.' with
    | Some index -> String.sub name (index + 1) (String.length name - index - 1)
    | None -> name
  in
  if String.starts_with ~prefix:"Builtin." name then Builtin
  else if String.starts_with ~prefix:"__closure_" last then Lambda
  else Package

let jsonEscape text =
  let buffer = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string buffer "\\\""
      | '\\' -> Buffer.add_string buffer "\\\\"
      | c when Char.code c < 0x20 ->
          Buffer.add_string buffer (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char buffer c)
    text;
  Buffer.contents buffer

(* One record per fn, in id order: an eight-byte header (text length in the
   low half, kind in the high half), then the row's opening text. *)
let namesBlob (fns : fnInfo list) =
  let buffer = Buffer.create 4096 in
  List.iter
    (fun fn ->
      let kind, kindCode =
        match fn.kind with
        | Package -> ("package", 0L)
        | Builtin -> ("builtin", 1L)
        | Lambda -> ("lambda", 2L)
      in
      let text =
        Printf.sprintf {|{"fn":"%s","kind":"%s","calls":|} (jsonEscape fn.name)
          kind
      in
      Buffer.add_int64_le buffer
        (Int64.logor
           (Int64.of_int (String.length text))
           (Int64.shift_left kindCode 32));
      Buffer.add_string buffer text)
    fns;
  Buffer.contents buffer
