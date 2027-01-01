// Render HTML from the release-note Markdown grammar and hash the UTF-8 bytes.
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

fun escape(text : string)
  text.replace-all("&","&amp;").replace-all("<","&lt;").replace-all(">","&gt;")

fun inline-text(cs : list<char>) : <div,exn> string
  match cs
    Nil -> ""
    Cons('*',Cons('*',rest)) ->
      val (text,more) = rest.span(fn(c) c != '*')
      "<strong>" ++ escape(text.string) ++ "</strong>" ++ inline-text(more.drop(2))
    Cons('`',rest) ->
      val (code,more) = rest.span(fn(c) c != '`')
      "<code>" ++ escape(code.string) ++ "</code>" ++ inline-text(more.drop(1))
    Cons('[',rest) ->
      val (label,url) = rest.span(fn(c) c != ']')
      val (dest,more) = url.drop(2).span(fn(c) c != ')')
      "<a href=\"" ++ dest.string ++ "\">" ++ label.string ++ "</a>" ++ inline-text(more.drop(1))
    Cons(c,rest) -> escape(c.string) ++ inline-text(rest)

fun render(block : string) : <div,exn> string
  match block.list
    Cons('#',Cons('#',Cons(' ',rest))) -> "<h2>" ++ inline-text(rest) ++ "</h2>\n"
    Cons('-',Cons(' ',_)) ->
      val items = block.split("\n").map(fn(line) "<li>" ++ inline-text(line.list.drop(2)) ++ "</li>\n")
      "<ul>\n" ++ items.join ++ "</ul>\n"
    cs -> "<p>" ++ inline-text(cs) ++ "</p>\n"

pub fun main()
  val notes = vector-init(number(arg(0)),fn(index)
    val i = (index + 1).show
    "## Release " ++ i ++ "\n\nRead **changes** & [notes](/docs/" ++ i ++ ").\n\n- Fix `a < b`\n- Test **build** ✓"
  )
  val html = notes.list.join("\n\n").split("\n\n").map(render).join
  checksum(html).println
