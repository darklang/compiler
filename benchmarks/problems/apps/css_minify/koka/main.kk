// Parse CSS blocks and merge neighboring rules after shortening values.
import std/core/bytes
import std/os/env
import std/core/vector

fun arg(i : int) : <ndet,exn> string
  match get-args()[i]
    Just(s) -> s
    Nothing -> throw("missing argument")


fun checksum(text : string) : int
  text.bytes.list.foldl(0,fn(h,b) (h * 131 + b) % 1000000007)

fun parts(text : string, sep : string)
  text.split(sep).map(fn(s) s.trim).filter(fn(s) s != "")

fun color(s : string)
  val v = s.to-lower
  match v.list
    ['#',a,b,c,d,e,f] | a == b && c == d && e == f -> "#" ++ a.string ++ c.string ++ e.string
    _ -> v

fun box(text : string)
  val sides = parts(text," ").map(fn(s) if s == "0px" then "0" else s)
  match sides
    [a,b,c,d] | b == d ->
      if a != c then [a,b,c].join(" ") elif a != b then [a,b].join(" ") else a
    _ -> sides.join(" ")

fun compact(decl : string) : exn string
  match parts(decl,":")
    [key,value] ->
      val short = match key
        "color" -> color(value)
        "background-color" -> color(value)
        "margin" -> box(value)
        "padding" -> box(value)
        _ -> value
      key ++ ":" ++ short
    _ -> throw("invalid declaration")

fun add(rules : list<(string,string)>, block : string) : exn list<(string,string)>
  val text = block.split("*/").reverse.head("")
  match parts(text,"{")
    [heading,body] ->
      val selectors = parts(heading,",").map(fn(s) s.replace-all(" > ",">")).join(",")
      val decl = parts(body,";").map(compact).join(";")
      match rules
        Cons((prev,d),rest) | d == decl -> Cons((prev ++ "," ++ selectors,d),rest)
        _ -> Cons((selectors,decl),rules)
    _ -> throw("invalid CSS block")

pub fun main()
  val rules = parts(arg(0),"}").foldl([],add)
  val output = rules.reverse.map(fn(r) r.fst ++ "{" ++ r.snd ++ "}").join
  (rules.length.show ++ " " ++ checksum(output).show).println
