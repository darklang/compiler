(* Search alternating walls using A* with a row-major priority tie breaker. *)
module Heap = Pqueue.MakeMin (struct
  type t = int * int

  let compare = compare
end)

let solve n closed =
  let queue = Heap.create () and distances = Array.make (n * n) max_int in
  let h x y = (2 * (n - 1)) - x - y in
  distances.(0) <- 0;
  Heap.add queue (h 0 0, 0);
  let rec search () =
    match Heap.pop_min queue with
    | None -> "unreachable"
    | Some (score, cell) ->
        let x = cell mod n and y = cell / n in
        let cost = score - h x y in
        if cell = (n * n) - 1 then string_of_int cost
        else (
          (if cost = distances.(cell) then
             let visit (u, v) =
               let gap = if u mod 10 = 2 then n - 1 else 0 in
               if
                 u >= 0 && v >= 0 && u < n && v < n
                 && not (u mod 5 = 2 && u < n - 1 && (closed || v <> gap))
               then
                 let adjacent = (v * n) + u in
                 if cost + 1 < distances.(adjacent) then (
                   distances.(adjacent) <- cost + 1;
                   Heap.add queue (cost + 1 + h u v, adjacent))
             in
             List.iter visit [ (x - 1, y); (x + 1, y); (x, y - 1); (x, y + 1) ]);
          search ())
  in
  search ()

let () =
  let n = int_of_string Sys.argv.(1) in
  Printf.printf "%s %s\n" (solve n false) (solve n true)
