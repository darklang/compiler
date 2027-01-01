// Insert and probe deterministic key streams using key-indexed list links.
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


fun advance(n : int)
  (1103515245 * n + 12345) % 2147483648

pub fun main()
  val capacity = number(arg(0))
  val requests = number(arg(1))
  val root = capacity * 10
  var prev := vector-init(root + 1,fn(i) if i == root then root else -1)
  var next := vector-init(root + 1,fn(_) root)
  var size := 0
  fun link(a : int, b : int)
    next[a] := b
    prev[b] := a
  fun promote(key : int)
    if prev[key] >= 0 then link(prev[key],next[key])
    elif size == capacity then
      val first = next[root]
      link(root,next[first])
      prev[first] := -1
    else size := size + 1
    link(prev[root],key)
    link(key,root)
  var a := 0
  var b := 1
  var hits := 0
  for(1,requests) fn(_)
    a := advance(a)
    b := advance(b)
    promote(a % root)
    val key = b % root
    if prev[key] >= 0 then
      promote(key)
      hits := hits + 1
  (hits.show ++ " " ++ (requests - hits).show).println
