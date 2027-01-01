// Decode the generated coordinate JSON by field name into typed points.
import std/num/float64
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


type point
  Point(x : float64, y : float64, z : float64)

fun decode(text : string) : <div,exn> list<point>
  val data = text.vector
  var i := 0
  fun expect(c : char)
    if data[i] != c then throw("invalid coordinate document")
    i := i + 1
  fun key()
    expect('"')
    val start = i
    while{ data[i] != '"' }
      i := i + 1
    val name = vector-init(i - start,fn(j) data[start + j]).string
    expect('"')
    expect(':')
    name
  fun field()
    val name = key()
    val start = i
    while{ data[i].is-digit || data[i] == '-' || data[i] == '.' }
      i := i + 1
    val token = vector-init(i - start,fn(j) data[start + j]).string
    match token.parse-float64
      Just(v) -> (name,v)
      Nothing -> throw("invalid coordinate")
  expect('{')
  if key() != "coordinates" then throw("missing coordinates")
  expect('[')
  var points := []
  while{ data[i] != ']' }
    expect('{')
    val a = field()
    expect(',')
    val b = field()
    expect(',')
    val c = field()
    expect('}')
    fun get(k : string)
      match [a,b,c].find(fn(pair) pair.fst == k)
        Just(pair) -> pair.snd
        Nothing -> throw("missing coordinate")
    points := Cons(Point(get("x"),get("y"),get("z")),points)
    if data[i] == ',' then i := i + 1
  expect(']')
  expect('}')
  points.reverse

pub fun main()
  val pair = "{\"x\":2.0,\"y\":0.5,\"z\":0.25},{\"z\":-0.5,\"x\":1.25,\"y\":3.0}"
  val rows = vector-init(number(arg(0)),fn(_) pair).list.join(",")
  val points = decode("{\"coordinates\":[" ++ rows ++ "]}")
  val total = points.foldl(0.0,fn(s,p) s + p.x + 2.0 * p.y + 4.0 * p.z)
  (4.0 * total).truncate.int.println
