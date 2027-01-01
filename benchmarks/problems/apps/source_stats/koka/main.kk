// Carry block-comment state across lines and aggregate by file extension.
import std/os/env
import std/core/vector

fun arg(i : int) : <ndet,exn> string
  match get-args()[i]
    Just(s) -> s
    Nothing -> throw("missing argument")


type mode
  Plain
  Quoted(delimiter : char)
  Block

fun scan(cs : list<char>, python : bool, mode : mode, kind : int) : div (bool,int)
  match (mode,cs)
    (Block,Nil) -> (True,kind)
    (_,Nil) -> (False,kind)
    (Block,Cons('*',Cons('/',rest))) -> scan(rest,python,Plain,kind)
    (Block,Cons(_,rest)) -> scan(rest,python,Block,kind)
    (Quoted(_),Cons('\\',Cons(_,rest))) -> scan(rest,python,mode,1)
    (Quoted(q),Cons(c,rest)) -> scan(rest,python,if c == q then Plain else mode,1)
    (Plain,Cons(c,rest)) | c.is-white -> scan(rest,python,Plain,kind)
    (Plain,Cons('#',_)) | python -> (False,min(2,kind))
    (Plain,Cons('/',Cons('/',_))) | !python -> (False,min(2,kind))
    (Plain,Cons('/',Cons('*',rest))) | !python -> scan(rest,python,Block,min(2,kind))
    (Plain,Cons(c,rest)) | c == '"' || c == '\'' -> scan(rest,python,Quoted(c),1)
    (Plain,Cons(_,rest)) -> scan(rest,python,Plain,1)

pub fun main()
  val languages = ["JavaScript","Python","Rust"].vector
  var counts := vector-init(12,fn(_) 0)
  var block := False
  arg(0).split("\n@@\n").foreach fn(file)
    match file.split("\n")
      Cons(path,lines) ->
        val offset = match path.split(".").reverse.head("")
          "js" -> 0
          "py" -> 4
          "rs" -> 8
          _ -> throw("unsupported source")
        counts[offset] := counts[offset] + 1
        block := False
        lines.foreach fn(line)
          val (next,kind) = scan(line.list,offset == 4,if block then Block else Plain,if block then 2 else 3)
          block := next
          counts[offset + kind] := counts[offset + kind] + 1
      _ -> throw("missing path")
  var output := []
  for(0,2) fn(i)
    if counts[i * 4] > 0 then
      val fields = vector-init(4,fn(j) counts[4 * i + j].show).list
      output := Cons(Cons(languages[i],fields).join(","),output)
  output.reverse.join(";").println
