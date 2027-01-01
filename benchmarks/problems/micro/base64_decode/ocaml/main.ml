(* Decode standard Base64 quartets and check all unpadded bytes. *)
let decode text =
  let table = Array.make 256 (-1) in
  String.iteri
    (fun i c -> table.(Char.code c) <- i)
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  let value i =
    let c = text.[i] in
    let v = table.(Char.code c) in
    if c = '=' then 0 else if v < 0 then invalid_arg "base64" else v
  in
  let out = Buffer.create (String.length text / 4 * 3) in
  let emit n = Buffer.add_char out (Char.chr (n land 255)) in
  for block = 0 to (String.length text / 4) - 1 do
    let i = block * 4 in
    let bits =
      (value i lsl 18)
      lor (value (i + 1) lsl 12)
      lor (value (i + 2) lsl 6)
      lor value (i + 3)
    in
    emit (bits lsr 16);
    if text.[i + 2] <> '=' then emit (bits lsr 8);
    if text.[i + 3] <> '=' then emit bits
  done;
  Buffer.contents out

let () =
  let repeat s =
    String.concat "" (List.init (int_of_string Sys.argv.(1)) (fun _ -> s))
  in
  let raw = repeat "Dark!#$%1234" ^ "x" in
  let encoded = repeat "RGFyayEjJCUxMjM0" ^ "eA==" in
  if decode encoded <> raw then failwith "Base64 decode mismatch";
  Printf.printf "%d\n" (String.length raw)
