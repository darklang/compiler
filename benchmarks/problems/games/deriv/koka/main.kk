// Differentiate x^x and gather constants in sums and products.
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
  X
  Binary(product : bool, left : expr, right : expr)
  Power(base : expr, exponent : expr)
  Ln(body : expr)

fun combine(product : bool, a : expr, b : expr) : div expr
  val identity = if product then 1 else 0
  match (a,b)
    (Num(x),Num(y)) -> Num(if product then x * y else x + y)
    (Num(0),_) | product -> Num(0)
    (_,Num(0)) | product -> Num(0)
    (Num(x),_) | x == identity -> b
    (_,Num(x)) | x == identity -> a
    (_,Num(_)) -> combine(product,b,a)
    (Num(_),Binary(op,Num(x),y)) | op == product -> combine(product,combine(product,a,Num(x)),y)
    (_,Binary(op,Num(x),y)) | op == product -> combine(product,Num(x),combine(product,a,y))
    (Binary(op,x,y),_) | op == product -> combine(product,x,combine(product,y,b))
    _ -> Binary(product,a,b)

fun add(a : expr, b : expr) : div expr
  combine(False,a,b)

fun mul(a : expr, b : expr) : div expr
  combine(True,a,b)

fun diff(e : expr) : div expr
  match e
    Num(_) -> Num(0)
    X -> Num(1)
    Ln(f) -> mul(diff(f),Power(f,Num(-1)))
    Binary(False,f,g) -> add(diff(f),diff(g))
    Binary(True,f,g) -> add(mul(f,diff(g)),mul(g,diff(f)))
    Power(f,g) -> mul(e,add(mul(mul(g,diff(f)),Power(f,Num(-1))),mul(Ln(f),diff(g))))

fun leaves(e : expr) : div int
  match e
    Binary(_,a,b) -> leaves(a) + leaves(b)
    Power(a,b) -> leaves(a) + leaves(b)
    Ln(f) -> leaves(f)
    _ -> 1

pub fun main()
  var tree := Power(X,X)
  for(1,number(arg(0))) fn(_)
    tree := diff(tree)
  leaves(tree).println
