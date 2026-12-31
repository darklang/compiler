# Parse release notes and render headings, paragraphs, lists and inline spans.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg exposing [Arg]
import pf.Stdout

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
    List.walk(Str.to_utf8(source), 0, |acc, byte| Num.rem(acc * 131 + Num.to_i64(byte), 1000000007))

to_text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid UTF-8")

Block : [Heading Str, Paragraph Str, Bullets (List Str)]
Span : [Text Str, Strong Str, Code Str, Link Str Str]

escape = |s|
    s
    |> Str.split_on("&")
    |> Str.join_with("&amp;")
    |> Str.split_on("<")
    |> Str.join_with("&lt;")
    |> Str.split_on(">")
    |> Str.join_with("&gt;")

# Delimiters are ASCII. Keep all other UTF-8 bytes intact.
take_span : List U8, U8, List U8 -> (Str, List U8)
take_span = |bytes, delimiter, acc|
    when bytes is
        [] -> crash("unterminated span")
        [c, .. as rest] ->
            if c == delimiter then
                (to_text(acc), rest)
            else
                take_span(rest, delimiter, List.append(acc, c))

flush = |plain, spans|
    if List.is_empty(plain) then spans else List.append(spans, Text(to_text(plain)))

parse_spans : List U8, List U8, List Span -> List Span
parse_spans = |bytes, plain, spans|
    when bytes is
        [] -> flush(plain, spans)
        ['*', '*', .. as rest] ->
            (bold, tail) = take_span(rest, '*', [])
            when tail is
                ['*', .. as more] -> parse_spans(more, [], List.append(flush(plain, spans), Strong(bold)))
                _ -> crash("unterminated strong span")

        ['`', .. as rest] ->
            (code, tail) = take_span(rest, '`', [])
            parse_spans(tail, [], List.append(flush(plain, spans), Code(code)))

        ['[', .. as rest] ->
            (label, tail) = take_span(rest, ']', [])
            when tail is
                ['(', .. as destination] ->
                    (url, more) = take_span(destination, ')', [])
                    parse_spans(more, [], List.append(flush(plain, spans), Link(label, url)))

                _ -> crash("missing link destination")

        [c, .. as rest] -> parse_spans(rest, List.append(plain, c), spans)

render_span = |span|
    when span is
        Text(s) -> escape(s)
        Strong(s) -> "<strong>${escape(s)}</strong>"
        Code(s) -> "<code>${escape(s)}</code>"
        Link(label, url) -> "<a href=\"${escape(url)}\">${escape(label)}</a>"

inline_html = |s|
    parse_spans(Str.to_utf8(s), [], []) |> List.map(render_span) |> Str.join_with("")

parse_block : Str -> Block
parse_block = |s|
    when Str.to_utf8(s) is
        ['#', '#', ' ', .. as heading] -> Heading(to_text(heading))
        ['-', ' ', ..] ->
            lines = Str.split_on(s, "\n")
            Bullets(List.map(lines, |line| to_text(List.drop_first(Str.to_utf8(line), 2))))

        _ -> Paragraph(s)

render = |block|
    when block is
        Heading(s) -> "<h2>${inline_html(s)}</h2>\n"
        Paragraph(s) -> "<p>${inline_html(s)}</p>\n"
        Bullets(lines) ->
            items = List.map(lines, |line| "<li>${inline_html(line)}</li>\n")
            "<ul>\n${Str.join_with(items, "")}</ul>\n"

section = |i|
    id = Num.to_str(i + 1)
    "## Release ${id}\n\nRead **changes** & [notes](/docs/${id}).\n\n- Fix `a < b`\n- Test **build** ✓"

main! = |args|
    range(argument(args, 0))
    |> List.map(section)
    |> Str.join_with("\n\n")
    |> Str.split_on("\n\n")
    |> List.map(parse_block)
    |> List.map(render)
    |> Str.join_with("")
    |> checksum
    |> Num.to_str
    |> Stdout.line!
