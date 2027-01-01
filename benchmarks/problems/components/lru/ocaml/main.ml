(* Keep a doubly linked recency queue indexed by keys from two LCG streams. *)
let advance n = ((n * 1103515245) + 12345) land 0x7fffffff

let () =
  let capacity = int_of_string Sys.argv.(1)
  and requests = int_of_string Sys.argv.(2) in
  let limit = capacity * 10 in
  let prev = Array.make (limit + 1) limit
  and next = Array.make (limit + 1) limit in
  let present = Array.make limit false in
  let size = ref 0 in
  let link a b =
    next.(a) <- b;
    prev.(b) <- a
  in
  let unlink k = link prev.(k) next.(k) in
  let promote k =
    if present.(k) then unlink k
    else (
      if !size = capacity then (
        let oldest = next.(limit) in
        unlink oldest;
        present.(oldest) <- false)
      else incr size;
      present.(k) <- true);
    link prev.(limit) k;
    link k limit
  in
  let rec loop n a b hits =
    if n = 0 then Printf.printf "%d %d\n" hits (requests - hits)
    else
      let a = advance a and b = advance b in
      promote (a mod limit);
      let k = b mod limit in
      if present.(k) then (
        promote k;
        loop (n - 1) a b (hits + 1))
      else loop (n - 1) a b hits
  in
  loop requests 0 1 0
