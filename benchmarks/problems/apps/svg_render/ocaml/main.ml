(* Parse opaque SVG geometry and sample the topmost shape at each pixel center. *)
type shape = {
  top : int;
  bottom : int;
  color : int;
  covers : int -> int -> bool;
}

let tag line =
  let attr word =
    match String.split_on_char '"' word with
    | [ key; value; _ ] -> (String.sub key 0 (String.length key - 1), value)
    | _ -> invalid_arg word
  in
  match String.split_on_char ' ' line |> List.filter (( <> ) "") with
  | name :: words -> (
      let fields = List.map attr words in
      ( name,
        fun key ->
          match List.assoc_opt key fields with
          | Some v -> v
          | None -> invalid_arg key ))
  | _ -> invalid_arg line

let shape line =
  let name, attr = tag line in
  let number k = int_of_string (attr k) in
  let color = 0x1000000 + int_of_string ("0x" ^ String.sub (attr "fill") 1 6) in
  match name with
  | "<rect" ->
      let left = number "x" and top = number "y" in
      let right = left + number "width" in
      {
        top;
        bottom = top + number "height";
        color;
        covers = (fun x _ -> left <= x && x < right);
      }
  | "<circle" ->
      let cx = number "cx" and cy = number "cy" and r = number "r" in
      let covers x y =
        let dx = (2 * (x - cx)) + 1 and dy = (2 * (y - cy)) + 1 in
        (dx * dx) + (dy * dy) <= 4 * r * r
      in
      { top = cy - r; bottom = cy + r; color; covers }
  | _ -> invalid_arg name

let render header shapes =
  let _, attr = tag header in
  let width = int_of_string (attr "width")
  and height = int_of_string (attr "height") in
  let count = ref 0 and hash = ref 0 in
  for y = 0 to height - 1 do
    let active = List.filter (fun s -> s.top <= y && y < s.bottom) shapes in
    for x = 0 to width - 1 do
      let color =
        match List.find_opt (fun s -> s.covers x y) active with
        | Some s ->
            incr count;
            s.color
        | None -> 0
      in
      hash := ((!hash * 131) + color) mod 1000000007
    done
  done;
  Printf.printf "%d %d\n" !count !hash

let () =
  match String.split_on_char '\n' (String.trim Sys.argv.(1)) with
  | header :: rest -> (
      match List.rev rest with
      | "</svg>" :: lines -> render header (List.map shape lines)
      | _ -> invalid_arg "svg")
  | _ -> invalid_arg "svg"
