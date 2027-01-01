# Render a dated journal and publish pages in the private working directory.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg exposing [Arg]
import pf.Stdout
import pf.File

argument : List Arg, U64 -> I64
argument = |args, index|
    when List.get(args, index + 1) is
        Ok(arg) ->
            when Str.to_i64(Arg.display(arg)) is
                Ok(n) -> n
                Err(_) -> crash("invalid benchmark argument")

        Err(_) -> crash("missing benchmark argument")

range : I64 -> List I64
range = |n| List.range({ start: At(0), end: Before(n) })

checksum : Str -> I64
checksum = |source|
    List.walk(Str.to_utf8(source), 0, |acc, byte| Num.rem(acc * 31 + Num.to_i64(byte), 1000000007))

to_text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid UTF-8")

compare_bytes : List U8, List U8 -> [LT, EQ, GT]
compare_bytes = |a, b|
    when a is
        [] -> if List.is_empty(b) then EQ else LT
        [x, .. as xs] ->
            when b is
                [] -> GT
                [y, .. as ys] -> if x == y then compare_bytes(xs, ys) else Num.compare(x, y)

sample = |index|
    i = index + 1
    day = Num.rem(i * 17, 28) + 1
    padded = if day < 10 then "0${Num.to_str(day)}" else Num.to_str(day)
    km = Num.to_str(Num.rem(i, 11) + 1)
    "2026-05-${padded}\n# Field notes ${Num.to_str(i)}: tides & trails\n\nWe followed the coast for ${km} km from the café.\n\n## At the crossing\nThe tide was < 1 m and the path was clear.\n> Leave the gate as you found it.\n"

parse = |source|
    when Str.split_on(source, "\n") is
        [date, heading, .. as lines] ->
            title = to_text(List.drop_first(Str.to_utf8(heading), 2))
            { date, title, lines }
        _ -> crash("invalid post")

compare = |a, b|
    when compare_bytes(Str.to_utf8(b.date), Str.to_utf8(a.date)) is
        EQ -> compare_bytes(Str.to_utf8(b.title), Str.to_utf8(a.title))
        other -> other

escape = |s|
    s
    |> Str.replace_each("&", "&amp;")
    |> Str.replace_each("<", "&lt;")
    |> Str.replace_each(">", "&gt;")
    |> Str.replace_each("'", "&#x27;")
    |> Str.replace_each("\"", "&quot;")

block = |s|
    when Str.to_utf8(s) is
        [] -> ""
        ['#', '#', ' ', .. as heading] -> "<h2>${escape(to_text(heading))}</h2>\n"
        ['>', ' ', .. as quote] -> "<blockquote>${escape(to_text(quote))}</blockquote>\n"
        _ -> "<p>${escape(s)}</p>\n"

page = |title, body|
    "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><title>${title}</title></head>\n<body><h1>${title}</h1>\n${body}</body></html>\n"

render = |post, i|
    name = "post-${Num.to_str(i + 1)}.html"
    title = escape(post.title)
    date = "<time>${escape(post.date)}</time>"
    content = List.map(post.lines, block) |> Str.join_with("")
    html = page(title, "${date}\n${content}<a href=\"index.html\">Journal</a>\n")
    link = "<li>${date} <a href=\"${name}\">${title}</a></li>\n"
    { name, html, link }

publish! = |pages, total|
    when pages is
        [] -> Stdout.line!(Num.to_str(total))
        [entry, .. as rest] ->
            when File.write_utf8!(entry.html, entry.name) is
                Ok(_) -> publish!(rest, total + checksum(entry.html))
                Err(_) -> crash("cannot write page")

main! = |args|
    entries =
        range(argument(args, 0))
        |> List.map(sample)
        |> List.map(parse)
        |> List.sort_with(compare)
        |> List.map_with_index(render)

    links = List.map(entries, |entry| entry.link) |> Str.join_with("")
    index = page("Journal", "<ol>\n${links}</ol>\n")
    publish!(List.append(entries, { name: "index.html", html: index, link: "" }), 0)
