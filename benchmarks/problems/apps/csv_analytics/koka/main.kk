// Parse quoted CSV and group response outcomes by borough and agency.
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


fun csv(text : string) : div list<string>
  fun scan(cs : list<char>, quoted : bool, field : string, fields : list<string>) : div list<string>
    match cs
      Nil -> Cons(field,fields).reverse
      Cons('"',Cons('"',rest)) | quoted -> scan(rest,True,field ++ "\"",fields)
      Cons('"',rest) -> scan(rest,!quoted,field,fields)
      Cons(',',rest) | !quoted -> scan(rest,False,"",Cons(field,fields))
      Cons(c,rest) -> scan(rest,quoted,field ++ c.string,fields)
  scan(text.list,False,"",[])

type service
  Service(category : string, agency : string, target : int)
type totals
  Totals(group-key : string, pending : int, timely : int, late : int, hours : int)

fun service-row(row : string) : <div,exn> service
  match csv(row)
    [kind,agency,hours] -> Service(kind,agency,number(hours))
    _ -> throw("invalid service")

fun update(groups : list<totals>, key : string, elapsed : string, target : int) : <div,exn> list<totals>
  fun count(t : totals)
    if elapsed == "" then Totals(key,t.pending + 1,t.timely,t.late,t.hours)
    else
      val h = number(elapsed)
      if h <= target then Totals(key,t.pending,t.timely + 1,t.late,t.hours + h)
      else Totals(key,t.pending,t.timely,t.late + 1,t.hours + h)
  match groups
    Cons(t,rest) | t.group-key == key -> Cons(count(t),rest)
    Cons(t,rest) | t.group-key < key -> Cons(t,update(rest,key,elapsed,target))
    _ -> Cons(count(Totals(key,0,0,0,0)),groups)

pub fun main()
  match arg(0).split("\n\n")
    [lookup,rows] ->
      val services = lookup.split("\n").map(service-row)
      var groups := []
      rows.split("\n").foreach fn(row)
        match csv(row)
          [_,borough,kind,elapsed] ->
            match services.find(fn(s) s.category == kind)
              Just(s) -> groups := update(groups,borough ++ "/" ++ s.agency,elapsed,s.target)
              Nothing -> ()
          _ -> throw("invalid request")
      groups.map(fn(t) [t.group-key,t.pending.show,t.timely.show,t.late.show,t.hours.show].join(",")).join(";").println
    _ -> throw("expected service and request tables")
