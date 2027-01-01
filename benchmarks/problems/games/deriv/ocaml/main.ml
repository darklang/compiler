(* Differentiate x^x, gathering constants when constructing sums and products. *)
type op = Add | Mul

type expr =
  | Num of int
  | X
  | Bin of op * expr * expr
  | Pow of expr * expr
  | Ln of expr

let rec combine op a b =
  let id = if op = Add then 0 else 1 in
  let f = combine op in
  match (a, b) with
  | Num x, Num y -> Num (if op = Add then x + y else x * y)
  | (Num 0, _ | _, Num 0) when op = Mul -> Num 0
  | Num x, _ when x = id -> b
  | _, Num x when x = id -> a
  | _, Num _ -> f b a
  | Num _, Bin (o, (Num _ as n), rest) when o = op -> f (f a n) rest
  | _, Bin (o, (Num _ as n), rest) when o = op -> f n (f a rest)
  | Bin (o, x, y), _ when o = op -> f x (f y b)
  | _ -> Bin (op, a, b)

let add = combine Add
let mul = combine Mul

let rec diff = function
  | Num _ -> Num 0
  | X -> Num 1
  | Ln f -> mul (diff f) (Pow (f, Num (-1)))
  | Bin (Add, f, g) -> add (diff f) (diff g)
  | Bin (Mul, f, g) -> add (mul f (diff g)) (mul g (diff f))
  | Pow (f, g) as e ->
      mul e
        (add (mul (mul g (diff f)) (Pow (f, Num (-1)))) (mul (Ln f) (diff g)))

let rec leaves = function
  | Num _ | X -> 1
  | Ln f -> leaves f
  | Bin (_, a, b) | Pow (a, b) -> leaves a + leaves b

let rec repeat n e = if n = 0 then e else repeat (n - 1) (diff e)

let () =
  Printf.printf "%d\n"
    (leaves (repeat (int_of_string Sys.argv.(1)) (Pow (X, X))))
