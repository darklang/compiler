(* Decode the generated JSON coordinate array by field name into typed points. *)
type point = { x : float; y : float; z : float }

let parse text =
  let input = Scanf.Scanning.from_string text in
  let rec points acc =
    Scanf.bscanf input {|{"%[^"]":%f,"%[^"]":%f,"%[^"]":%f}%c|}
      (fun a u b v c w sep ->
        let get name =
          if a = name then u
          else if b = name then v
          else if c = name then w
          else invalid_arg name
        in
        let acc = { x = get "x"; y = get "y"; z = get "z" } :: acc in
        match sep with
        | ',' -> points acc
        | ']' -> Scanf.bscanf input "} %!" (List.rev acc)
        | _ -> invalid_arg "array")
  in
  Scanf.bscanf input {|{"coordinates":[|} ();
  if String.ends_with ~suffix:"[]}" text then [] else points []

let () =
  let pair = {|{"x":2.0,"y":0.5,"z":0.25},{"z":-0.5,"x":1.25,"y":3.0}|} in
  let text =
    {|{"coordinates":[|}
    ^ String.concat "," (List.init (int_of_string Sys.argv.(1)) (fun _ -> pair))
    ^ "]}"
  in
  let sum =
    List.fold_left
      (fun total p -> total +. p.x +. (2. *. p.y) +. (4. *. p.z))
      0. (parse text)
  in
  Printf.printf "%d\n" (int_of_float (4. *. sum))
