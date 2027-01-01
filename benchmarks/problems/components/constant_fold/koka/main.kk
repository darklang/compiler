// Reassociate addition trees, fold adjacent constants and check evaluation.
import std/os/env
import std/core/vector

fun arg(i : int) : <ndet,exn> string
  match get-args()[i]
    Just(s) -> s
    Nothing -> throw("missing argument")

fun number(s : string) : exn int
  match s.parse-int
    Just(n) -> n
    Nothing -> throw("invalid number")


type expr
  Num(n : int)
  Var
  Add(left : expr, right : expr)

fun build(d : int, v : int) : div expr
  if d == 0 then (if v == 0 then Var else Num(v))
  else Add(build(d - 1,v + 1),build(d - 1,max(0,v - 1)))

fun attach(a : expr, b : expr) : div expr
  match a
    Add(x,y) -> Add(x,attach(y,b))
    _ -> Add(a,b)

fun reassociate(e : expr) : div expr
  match e
    Add(a,b) -> attach(reassociate(a),reassociate(b))
    _ -> e

fun simplify(e : expr) : div expr
  match e
    Add(a,b) ->
      match (simplify(a),simplify(b))
        (Num(x),Num(y)) -> Num(x + y)
        (Num(x),Add(Num(y),z)) -> Add(Num(x + y),z)
        (Num(x),Add(z,Num(y))) -> Add(Num(x + y),z)
        (x,y) -> Add(x,y)
    _ -> e

fun eval(e : expr) : div int
  match e
    Num(x) -> x
    Var -> 0
    Add(a,b) -> eval(a) + eval(b)

fun leaves(e : expr) : div int
  match e
    Add(a,b) -> leaves(a) + leaves(b)
    _ -> 1

pub fun main()
  val tree = build(number(arg(0)),1)
  val before = eval(tree)
  val result = simplify(reassociate(tree))
  if eval(result) != before then throw("evaluation changed")
  (before * 1000003 + leaves(result)).println
