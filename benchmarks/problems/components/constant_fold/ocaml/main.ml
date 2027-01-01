(* Reassociate additions and fold constants, preserving variable leaves. *)
type expr = Num of int | Var | Add of expr * expr

let rec build d v =
  if d = 0 then if v = 0 then Var else Num v
  else Add (build (d - 1) (v + 1), build (d - 1) (max 0 (v - 1)))

let rec append a b =
  match a with Add (x, y) -> Add (x, append y b) | _ -> Add (a, b)

let rec reassociate = function
  | Add (a, b) -> append (reassociate a) (reassociate b)
  | leaf -> leaf

let rec fold = function
  | Add (a, b) -> (
      match (fold a, fold b) with
      | Num x, Num y -> Num (x + y)
      | Num x, Add (Num y, z) | Num x, Add (z, Num y) -> Add (Num (x + y), z)
      | x, y -> Add (x, y))
  | leaf -> leaf

let rec eval = function Num n -> n | Var -> 0 | Add (a, b) -> eval a + eval b
let rec leaves = function Add (a, b) -> leaves a + leaves b | _ -> 1

let () =
  let tree = build (int_of_string Sys.argv.(1)) 1 in
  let before = eval tree in
  let after = fold (reassociate tree) in
  if eval after <> before then failwith "fold changed evaluation";
  Printf.printf "%d\n" ((before * 1000003) + leaves after)
