// Parse the JSON repository grammar, project piped queries and serialize the result.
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

type json
  Object(fields : list<(string,json)>)
  Array(items : list<json>)
  Atom(literal : string)

fun quoted(cs : list<char>) : exn (string,list<char>)
  match cs
    Cons('"',rest) ->
      val (key,more) = rest.span(fn(c) c != '"')
      (key.string,more.drop(1))
    _ -> throw("expected quoted key")

fun parse(cs : list<char>) : <div,exn> (json,list<char>)
  match cs
    Cons('{',rest) ->
      fun fields(input : list<char>, acc : list<(string,json)>) : <div,exn> (json,list<char>)
        match input
          Cons('}',tail) -> (Object(acc.reverse),tail)
          Cons(',',tail) -> fields(tail,acc)
          _ ->
            val (key,more) = quoted(input)
            match more
              Cons(':',text) ->
                val (item,tail) = parse(text)
                fields(tail,Cons((key,item),acc))
              _ -> throw("expected colon")
      fields(rest,[])
    Cons('[',rest) ->
      fun items(input : list<char>, acc : list<json>) : <div,exn> (json,list<char>)
        match input
          Cons(']',tail) -> (Array(acc.reverse),tail)
          Cons(',',tail) -> items(tail,acc)
          _ ->
            val (item,tail) = parse(input)
            items(tail,Cons(item,acc))
      items(rest,[])
    Cons('"',_) ->
      val (text,more) = quoted(cs)
      (Atom("\"" ++ text ++ "\""),more)
    Cons(c,_) | c.is-digit ->
      val (digits,more) = cs.span(fn(x) x.is-digit)
      (Atom(digits.string),more)
    _ -> throw("invalid JSON value")

fun lookup(doc : json, key : string) : exn json
  match doc
    Object(fields) ->
      match fields.find(fn(p) p.fst == key)
        Just(pair) -> pair.snd
        Nothing -> throw("missing key")
    _ -> throw("expected object")

fun project(doc : json, query : string) : exn json
  var piped := False
  var value := doc
  query.split("\"").foreach-indexed fn(i,part)
    if i % 2 == 1 then
      if piped then
        match value
          Array(items) -> value := Array(items.map(fn(item) lookup(item,part)))
          _ -> throw("expected array")
      else value := lookup(value,part)
    elif part == "|>" then piped := True
    elif part == "<|" then piped := False
    elif part != "" then throw("invalid operator")
  value

fun render(doc : json) : div string
  match doc
    Atom(s) -> s
    Array(items) -> "[" ++ items.map(render).join(",") ++ "]"
    Object(fields) -> "{" ++ fields.map(fn(p) "\"" ++ p.fst ++ "\":" ++ render(p.snd)).join(",") ++ "}"

pub fun main()
  val rows = vector-init(number(arg(0)),fn(i)
    "{\"id\":" ++ i.show ++ ",\"name\":\"repo-" ++ i.show ++ "\",\"owner\":{\"login\":\"user-" ++ i.show ++ "\"}}"
  )
  val (doc,_) = parse(("{\"items\":[" ++ rows.list.join(",") ++ "]}").list)
  val cols = arg(1).split(",").map(fn(q) project(doc,q))
  val result = match cols
    [single] -> single
    _ -> Array(cols)
  checksum(render(result)).println
