// Generate and publish a journal in the runner's private working directory.
import std/os/file
import std/os/path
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


type post
  Post(date : string, title : string, lines : list<string>)

fun sample(i : int)
  val day = i * 17 % 28 + 1
  val date = "2026-05-" ++ (if day < 10 then "0" else "") ++ day.show
  val title = "\n# Field notes " ++ i.show ++ ": tides & trails\n\n"
  val walk = "We followed the coast for " ++ (i % 11 + 1).show ++ " km from the café.\n\n"
  date ++ title ++ walk ++ "## At the crossing\nThe tide was < 1 m and the path was clear.\n> Leave the gate as you found it.\n"

fun parse(text : string)
  match text.split("\n")
    Cons(date,Cons(heading,lines)) -> Post(date,heading.list.drop(2).string,lines)
    _ -> throw("invalid post")

fun order(posts : list<post>, suffix : list<post>) : div list<post>
  match posts
    Nil -> suffix
    Cons(p,rest) ->
      fun place(parts : (list<post>,list<post>), q : post)
        val (left,right) = parts
        if q.date > p.date || (q.date == p.date && q.title > p.title) then
          (Cons(q,left),right)
        else (left,Cons(q,right))
      val (before,after) = rest.foldl(([],[]),place)
      val tail = order(after,suffix)
      order(before,Cons(p,tail))

fun escape(s : string)
  val text = s.replace-all("&","&amp;").replace-all("<","&lt;").replace-all(">","&gt;")
  text.replace-all("'","&#x27;").replace-all("\"","&quot;")

fun block(s : string)
  match s.list
    Nil -> ""
    Cons('#',Cons('#',Cons(' ',rest))) -> "<h2>" ++ escape(rest.string) ++ "</h2>\n"
    Cons('>',Cons(' ',rest)) -> "<blockquote>" ++ escape(rest.string) ++ "</blockquote>\n"
    _ -> "<p>" ++ escape(s) ++ "</p>\n"

fun publish(name : string, title : string, body : string)
  val start = "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><title>"
  val html = start ++ title ++ "</title></head>\n<body><h1>" ++ title ++ "</h1>\n" ++ body ++ "</body></html>\n"
  write-text-file(path(name),html,False)
  checksum(html)

fun checksum(text : string) : int
  text.bytes.list.foldl(0,fn(h,b) (h * 31 + b) % 1000000007)

pub fun main()
  val posts = vector-init(number(arg(0)),fn(i) parse(sample(i + 1))).list
  var total := 0
  val links = order(posts,[]).map-indexed(fn(i,p)
    val name = "post-" ++ (i + 1).show ++ ".html"
    val title = escape(p.title)
    val date = "<time>" ++ escape(p.date) ++ "</time>"
    val body = date ++ "\n" ++ p.lines.map(block).join ++ "<a href=\"index.html\">Journal</a>\n"
    total := total + publish(name,title,body)
    "<li>" ++ date ++ " <a href=\"" ++ name ++ "\">" ++ title ++ "</a></li>\n"
  )
  val index = publish("index.html","Journal","<ol>\n" ++ links.join ++ "</ol>\n")
  (total + index).println
