(* Traverse the low then high nibble of each byte in a 16-way word trie. *)
type node = { mutable count : int; children : node option array }

let node () = { count = 0; children = Array.make 16 None }
let root = node ()

let visit insert key =
  let word = "word" ^ string_of_int key in
  let rec walk current i =
    if i = String.length word * 2 then (
      if insert then current.count <- current.count + 1;
      current.count)
    else
      let slot = (Char.code word.[i / 2] lsr (4 * (i mod 2))) land 15 in
      match current.children.(slot) with
      | Some child -> walk child (i + 1)
      | None when insert ->
          let child = node () in
          current.children.(slot) <- Some child;
          walk child (i + 1)
      | None -> 0
  in
  walk root 0

let () =
  let n = int_of_string Sys.argv.(1) and vocab = int_of_string Sys.argv.(2) in
  for i = n downto 1 do
    ignore (visit true (i * 31 mod vocab))
  done;
  let sum = ref 1 in
  for i = vocab downto 0 do
    sum := ((!sum * 131) + visit false i) mod 1000000007
  done;
  Printf.printf "%d\n" !sum
