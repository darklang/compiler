// Rasterize the topmost active SVG shape at each pixel center.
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


type geometry
  Rect(left : int, right : int)
  Circle(cx : int, cy : int, radius : int)
type shape
  Shape(top : int, bottom : int, color : int, geometry : geometry)

fun tag(line : string) : exn (string,list<(string,string)>)
  match line.trim.split(" ")
    Cons(name,words) ->
      val attrs = words.map(fn(word)
        match word.split("=\"")
          [key,value] -> (key,value.split("\"").head(""))
          _ -> throw("invalid attribute")
      )
      (name,attrs)
    _ -> throw("invalid element")

fun attr(attrs : list<(string,string)>, key : string) : exn string
  match attrs.find(fn(p) p.fst == key)
    Just(p) -> p.snd
    Nothing -> throw("missing " ++ key)

fun parse(line : string) : exn shape
  val (name,attrs) = tag(line)
  fun num(key : string)
    number(attr(attrs,key))
  val color = attr(attrs,"fill").list.drop(1).foldl(1,fn(acc,c)
    acc * 16 + (if c.is-digit then c.int - 48 elif c.is-upper then c.int - 55 else c.int - 87)
  )
  match name
    "<rect" ->
      val x = num("x")
      val y = num("y")
      Shape(y,y + num("height"),color,Rect(x,x + num("width")))
    "<circle" ->
      val x = num("cx")
      val y = num("cy")
      val r = num("r")
      Shape(y - r,y + r,color,Circle(x,y,r))
    _ -> throw("invalid shape")

fun covers(g : geometry, x : int, y : int)
  match g
    Rect(l,r) -> l <= x && x < r
    Circle(cx,cy,r) ->
      val dx = 2 * (x - cx) + 1
      val dy = 2 * (y - cy) + 1
      dx * dx + dy * dy <= 4 * r * r

pub fun main()
  match arg(0).trim.split("\n")
    Cons(header,lines) ->
      val (_,attrs) = tag(header)
      val shapes = lines.reverse.drop(1).map(parse)
      val width = number(attr(attrs,"width"))
      val height = number(attr(attrs,"height"))
      var count := 0
      var hash := 0
      for(0,height - 1) fn(y)
        val active = shapes.filter(fn(s) s.top <= y && y < s.bottom)
        for(0,width - 1) fn(x)
          val color = match active.find(fn(s) covers(s.geometry,x,y))
            Just(s) -> s.color
            Nothing -> 0
          if color != 0 then count := count + 1
          hash := (hash * 131 + color) % 1000000007
      (count.show ++ " " ++ hash.show).println
    _ -> throw("missing SVG header")
