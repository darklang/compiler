(* Encode a padded byte vector with the standard Base64 alphabet. *)
let alphabet =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

let encode raw =
  let n = String.length raw in
  let byte i = if i < n then Char.code raw.[i] else 0 in
  let out = Buffer.create ((n + 2) / 3 * 4) in
  let emit i = Buffer.add_char out alphabet.[i land 63] in
  for block = 0 to ((n + 2) / 3) - 1 do
    let i = block * 3 in
    let bits = (byte i lsl 16) lor (byte (i + 1) lsl 8) lor byte (i + 2) in
    emit (bits lsr 18);
    emit (bits lsr 12);
    if i + 1 < n then emit (bits lsr 6) else Buffer.add_char out '=';
    if i + 2 < n then emit bits else Buffer.add_char out '='
  done;
  Buffer.contents out

let () =
  let repeat s =
    String.concat "" (List.init (int_of_string Sys.argv.(1)) (fun _ -> s))
  in
  let raw = repeat "Dark!#$%1234" ^ "x" in
  let expected = repeat "RGFyayEjJCUxMjM0" ^ "eA==" in
  if encode raw <> expected then failwith "Base64 encode mismatch";
  print_int (String.length raw);
  print_newline ()
