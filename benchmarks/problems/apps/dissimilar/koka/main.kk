// Retain the Myers edit path and absorb short equalities between changes.
import std/core/bytes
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


fun checksum(text : string) : int
  text.bytes.list.foldl(0,fn(h,b) (h * 131 + b) % 1000000007)

type chunk
  Same(text : string)
  Change(old : string, fresh : string)

fun diff(a : vector<char>, b : vector<char>) : <div,exn> list<chunk>
  val offset = a.length + b.length + 1
  var frontier := vector-init(2 * offset + 1,fn(_) (0,[]))
  var d := 0
  var k := 0
  var j := 0
  var found := False
  var edits := []
  while{ !found }
    k := 0 - d
    while{ !found && k <= d }
      val i = offset + k
      val (x,left) = frontier[i - 1]
      val (y,right) = frontier[i + 1]
      // Diagonals past the grid cannot contribute to the final path.
      val (start,path) =
        if d == 0 then (0,[])
        elif k == 0 - d || (k != d && x < y) then
          val pos = y - k - 1
          if pos >= b.length then (y,[]) else (y,Cons(Change("",b[pos].string),right))
        elif x >= a.length then (x + 1,[])
        else (x + 1,Cons(Change(a[x].string,""),left))
      j := start
      while{ j < a.length && j - k < b.length && a[j] == b[j - k] }
        j := j + 1
      val next = if j == start then path else Cons(Same(vector-init(j - start,fn(t) a[start + t]).string),path)
      frontier[i] := (j,next)
      if j == a.length && j - k == b.length then
        found := True
        edits := next
      k := k + 2
    d := d + 1
  edits

fun merge(acc : list<chunk>, edit : chunk)
  match (acc,edit)
    (Cons(Change(c,d),rest),Change(a,b)) -> Cons(Change(a ++ c,b ++ d),rest)
    _ -> Cons(edit,acc)

fun clean(acc : list<chunk>, edit : chunk) : div list<chunk>
  match (acc,edit)
    (Cons(Same(s),Cons(Change(a,b),rest)),Change(c,d)) ->
      if s.list.length <= min(max(a.list.length,b.list.length),max(c.list.length,d.list.length)) then
        clean(rest,Change(a ++ s ++ c,b ++ s ++ d))
      else Cons(edit,acc)
    _ -> Cons(edit,acc)

fun render(edit : chunk)
  fun tag(t : string, text : string)
    if text == "" then "" else "<" ++ t ++ ">" ++ text ++ "</" ++ t ++ ">"
  match edit
    Same(s) -> s
    Change(a,b) -> tag("del",a) ++ tag("ins",b)

pub fun main()
  val n = number(arg(0))
  val a = "Status X.Y\nRemove !!!\nAppend here\n".repeat(n)
  val b = "Status A.B\nRemove \nAppend here+++\n".repeat(n)
  val edits = diff(a.vector,b.vector).foldl([],merge).foldl([],clean)
  checksum(edits.reverse.map(render).join).println
