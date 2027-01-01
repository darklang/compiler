// Tokenize quoted JavaScript expressions and shorten function-local bindings.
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

fun quoted(cs : list<char>, acc : string) : <div,exn> (string,list<char>)
  match cs
    Cons('"',rest) -> (acc ++ "\"",rest)
    Cons('\\',Cons(c,rest)) -> quoted(rest,acc ++ "\\" ++ c.string)
    Cons(c,rest) -> quoted(rest,acc ++ c.string)
    Nil -> throw("unterminated string")

fun lex(cs : list<char>) : <div,exn> list<string>
  match cs
    Nil -> []
    Cons('/',Cons('/',_)) -> []
    Cons('"',rest) ->
      val (text,more) = quoted(rest,"\"")
      Cons(text,lex(more))
    Cons(c,rest) | c.is-alpha-num || c == '_' ->
      val (word,more) = rest.span(fn(ch) ch.is-alpha-num || ch == '_')
      Cons(c.string ++ word.string,lex(more))
    Cons(c,rest) | c == '+' || c == '*' || c == '=' || c == '}' -> Cons(c.string,lex(rest))
    Cons(_,rest) -> lex(rest)

fun resolve(names : list<(string,string)>, token : string)
  match names.find(fn(pair) pair.fst == token)
    Just(pair) -> pair.snd
    Nothing -> token

pub fun main()
  var names := []
  var next := 0
  var output := []
  fun emit(text : string)
    output := Cons(text,output)
  fun bind(name : string)
    val short = (97 + next).char.string
    names := Cons((name,short),names)
    next := next + 1
    short
  fun expression(tokens : list<string>)
    tokens.map(fn(t) resolve(names,t)).join
  arg(0).split("\n").foreach fn(line)
    match lex(line.list)
      Nil -> ()
      Cons("function",Cons(name,params)) ->
        names := []
        next := 0
        val args = params.map(bind)
        emit("function " ++ name ++ "(" ++ args.join(",") ++ "){")
      ["const",name,"=",a,"*",b] | a.list.all(fn(c) c.is-digit) && b.list.all(fn(c) c.is-digit) ->
        names := Cons((name,(number(a) * number(b)).show),names)
      Cons("const",Cons(name,Cons("=",tokens))) ->
        val rhs = expression(tokens)
        emit("const " ++ bind(name) ++ "=" ++ rhs ++ ";")
      Cons("return",tokens) -> emit("return " ++ expression(tokens))
      ["}"] -> emit("}")
      _ -> throw("unknown statement")
  val result = output.reverse.join
  (result.bytes.length.show ++ " " ++ checksum(result).show).println
