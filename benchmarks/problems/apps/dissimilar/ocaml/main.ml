(* Search Myers diagonals, retaining the edit path and merging small equalities. *)
let checksum text =
  String.fold_left
    (fun sum c -> ((sum * 131) + Char.code c) mod 1000000007)
    0 text

type chunk = Same of string | Change of string * string

let diff a b =
  let m = String.length a and n = String.length b in
  let offset = m + n + 1 in
  let frontier = Array.make ((2 * offset) + 1) (0, []) in
  let rec loop d k =
    let i = offset + k in
    let left, del = frontier.(i - 1) and right, ins = frontier.(i + 1) in
    let x, path =
      if d = 0 then (0, [])
        (* Diagonals past the grid cannot contribute to the final path. *)
      else if k = -d || (k <> d && left < right) then
        let y = right - k - 1 in
        if y >= n then (right, [])
        else (right, Change ("", String.sub b y 1) :: ins)
      else if left >= m then (left + 1, [])
      else (left + 1, Change (String.sub a left 1, "") :: del)
    in
    let rec snake j =
      if j < m && j - k < n && a.[j] = b.[j - k] then snake (j + 1) else j
    in
    let stop = snake x in
    let path =
      if stop = x then path else Same (String.sub a x (stop - x)) :: path
    in
    frontier.(i) <- (stop, path);
    if stop = m && stop - k = n then path
    else if k = d then loop (d + 1) (-d - 1)
    else loop d (k + 2)
  in
  loop 0 0

let merge chunks edit =
  match (edit, chunks) with
  | Change (a, b), Change (c, d) :: rest -> Change (a ^ c, b ^ d) :: rest
  | _ -> edit :: chunks

let rec clean chunks edit =
  match (chunks, edit) with
  | Same s :: Change (a, b) :: rest, Change (c, d)
    when String.length s
         <= min
              (max (String.length a) (String.length b))
              (max (String.length c) (String.length d)) ->
      clean rest (Change (a ^ s ^ c, b ^ s ^ d))
  | _ -> edit :: chunks

let tag t s = if s = "" then "" else Printf.sprintf "<%s>%s</%s>" t s t
let render = function Same s -> s | Change (a, b) -> tag "del" a ^ tag "ins" b

let () =
  let repeat s =
    String.concat "" (List.init (int_of_string Sys.argv.(1)) (fun _ -> s))
  in
  let path =
    diff
      (repeat "Status X.Y\nRemove !!!\nAppend here\n")
      (repeat "Status A.B\nRemove \nAppend here+++\n")
  in
  let edits = List.fold_left merge [] path in
  let out =
    List.fold_left clean [] edits |> List.rev_map render |> String.concat ""
  in
  Printf.printf "%d\n" (checksum out)
