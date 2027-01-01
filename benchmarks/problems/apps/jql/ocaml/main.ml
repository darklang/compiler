(* Parse repository JSON and evaluate the quoted-key and array-pipe query subset. *)
let checksum text =
  String.fold_left
    (fun sum c -> ((sum * 131) + Char.code c) mod 1000000007)
    0 text

type json =
  | Object of (string * json) list
  | Array of json list
  | Atom of string

let parse source =
  let i = ref 0 in
  let take () =
    let c = source.[!i] in
    incr i;
    c
  in
  let expect c = if take () <> c then invalid_arg "json" in
  let quoted () =
    expect '"';
    let start = !i in
    while take () <> '"' do () done;
    String.sub source start (!i - start - 1)
  in
  let rec value () =
    match source.[!i] with
    | '{' ->
        incr i;
        Object (items '}' field)
    | '[' ->
        incr i;
        Array (items ']' value)
    | '"' -> Atom ("\"" ^ quoted () ^ "\"")
    | '0' .. '9' ->
        let start = !i in
        while source.[!i] >= '0' && source.[!i] <= '9' do
          incr i
        done;
        Atom (String.sub source start (!i - start))
    | _ -> invalid_arg "value"
  and field () =
    let key = quoted () in
    expect ':';
    (key, value ())
  and items : 'a. char -> (unit -> 'a) -> 'a list =
   fun close item ->
    if source.[!i] = close then (
      incr i;
      [])
    else
      let x = item () in
      match take () with
      | ',' -> x :: items close item
      | c when c = close -> [ x ]
      | _ -> invalid_arg "separator"
  in
  value ()

let lookup key = function
  | Object fields -> (
      match List.assoc_opt key fields with
      | Some v -> v
      | None -> invalid_arg key)
  | _ -> invalid_arg "expected object"

let project root query =
  let rec walk piped value = function
    | [] | [ "" ] | [ "<|" ] -> value
    | operator :: key :: rest ->
        let piped =
          match operator with
          | "|>" -> true
          | "" -> piped
          | _ -> invalid_arg operator
        in
        let result =
          match (piped, value) with
          | true, Array xs -> Array (List.map (lookup key) xs)
          | false, _ -> lookup key value
          | _ -> invalid_arg "pipe"
        in
        walk piped result rest
    | _ -> invalid_arg "query"
  in
  walk false root (String.split_on_char '"' query)

let rec render = function
  | Atom s -> s
  | Array values -> "[" ^ String.concat "," (List.map render values) ^ "]"
  | Object fields ->
      "{"
      ^ String.concat ","
          (List.map (fun (k, v) -> Printf.sprintf "%S:%s" k (render v)) fields)
      ^ "}"

let () =
  let rows =
    List.init
      (int_of_string Sys.argv.(1))
      (fun i ->
        Printf.sprintf
          {|{"id":%d,"name":"repo-%d","owner":{"login":"user-%d"}}|} i i i)
  in
  let doc = parse ({|{"items":[|} ^ String.concat "," rows ^ "]}") in
  let columns =
    List.map (project doc) (String.split_on_char ',' Sys.argv.(2))
  in
  let out = match columns with [ x ] -> x | _ -> Array columns in
  Printf.printf "%d\n" (checksum (render out))
