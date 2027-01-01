// Search alternating walls using A* with a row-major binary min-heap.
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


fun solve(n : int, closed : bool) : <div,exn> string
  val cells = n * n
  var distance := vector-init(cells,fn(_) cells)
  var heap := vector-init(4 * cells + 1,fn(_) 0)
  var size := 0
  var i := 0
  var done := False
  fun push(key : int)
    size := size + 1
    i := size
    while { i > 1 && heap[i / 2] > key }
      heap[i] := heap[i / 2]
      i := i / 2
    heap[i] := key
  fun pop()
    val key = heap[1]
    val last = heap[size]
    size := size - 1
    i := 1
    done := False
    while { !done && 2 * i <= size }
      val j = 2 * i
      val child = if j < size && heap[j + 1] < heap[j] then j + 1 else j
      if heap[child] >= last then done := True
      else
        heap[i] := heap[child]
        i := child
    heap[i] := last
    key
  fun h(x : int, y : int)
    2 * (n - 1) - x - y
  fun visit(x : int, y : int, cost : int)
    val gap = if x % 10 == 2 then n - 1 else 0
    val wall = x % 5 == 2 && x < n - 1 && (closed || y != gap)
    if x >= 0 && y >= 0 && x < n && y < n && !wall then
      val cell = y * n + x
      if distance[cell] > cost then
        distance[cell] := cost
        push((cost + h(x,y)) * cells + cell)
  distance[0] := 0
  push(h(0,0) * cells)
  var answer := "unreachable"
  while { size > 0 }
    val key = pop()
    val cell = key % cells
    val x = cell % n
    val y = cell / n
    val cost = key / cells - h(x,y)
    if cell == cells - 1 then
      answer := cost.show
      size := 0
    elif distance[cell] == cost then
      visit(x - 1,y,cost + 1)
      visit(x + 1,y,cost + 1)
      visit(x,y - 1,cost + 1)
      visit(x,y + 1,cost + 1)
  answer

pub fun main()
  val n = number(arg(0))
  (solve(n,False) ++ " " ++ solve(n,True)).println
