// Report unused local and imported names and undefined expressions.
import std/os/env
import std/core/vector

fun arg(i : int) : <ndet,exn> string
  match get-args()[i]
    Just(s) -> s
    Nothing -> throw("missing argument")


type binding
  Binding(identifier : string, message : string, used : bool)

fun words(text : string)
  val code = text.split("#").head("")
  val clean = ["(",")",",",":","+","*","\t"].foldl(code,fn(s,sep) s.replace-all(sep," "))
  clean.split(" ").filter(fn(s) s != "")

fun unused(scope : list<binding>)
  scope.reverse.filter(fn(b) !b.used).map(fn(b) b.message)

fun mark(scope : list<binding>, key : string)
  scope.map(fn(b) if b.identifier == key then Binding(b.identifier,b.message,True) else b)

pub fun main()
  var imports := []
  var locals := []
  var diagnostics := []
  var line := 0
  fun bind(name : string, code : string)
    Binding(name,line.show ++ ":" ++ code ++ ":" ++ name,False)
  fun flush(scope : list<binding>)
    unused(scope).foreach fn(msg)
      diagnostics := Cons(msg,diagnostics)
  fun read(name : string)
    if name.list.all(fn(c) c.is-digit) then ()
    elif locals.any(fn(b) b.identifier == name) then locals := mark(locals,name)
    elif imports.any(fn(b) b.identifier == name) then imports := mark(imports,name)
    else diagnostics := Cons(line.show ++ ":F821:" ++ name,diagnostics)
  arg(0).split("\n").foreach fn(text)
    line := line + 1
    match words(text)
      Nil -> ()
      ["import",name] -> imports := Cons(bind(name,"F401"),imports)
      ["from",_,"import",name] -> imports := Cons(bind(name,"F401"),imports)
      Cons("def",Cons(_,params)) ->
        flush(locals)
        locals := params.map(fn(p) bind(p,"ARG001")).reverse
      Cons("return",expr) -> expr.foreach(read)
      Cons(name,Cons("=",expr)) ->
        expr.foreach(read)
        locals := Cons(bind(name,"F841"),locals)
      _ -> throw("invalid Python line")
  flush(locals)
  flush(imports)
  diagnostics.reverse.join(";").println
