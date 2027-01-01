# Shorten values and merge neighboring flat CSS rules.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

at : List a, U64 -> a
at = |xs, index|
    when List.get(xs, index) is
        Ok(x) -> x
        Err(_) -> crash("benchmark index out of bounds")

parts = |source, separator|
    Str.split_on(source, separator)
    |> List.map(Str.trim)
    |> List.keep_if(|part| part != "")

declaration = |text|
    when Str.split_on(text, ":") is
        [property, value] -> { property: Str.trim(property), value: Str.trim(value) }
        _ -> crash("invalid declaration")

parse = |block|
    source =
        when Str.split_on(block, "*/") is
            [_, body] -> body
            [body] -> body
            _ -> crash("invalid comment")
    when Str.split_on(source, "{") is
        [head, body] -> { selectors: parts(head, ","), declarations: List.map(parts(body, ";"), declaration) }
        _ -> crash("invalid rule")

color = |value|
    lower = Str.with_ascii_lowercased(value)
    when Str.to_utf8(lower) is
        [35, r, r2, g, g2, b, b2] if r == r2 and g == g2 and b == b2 ->
            when Str.from_utf8([35, r, g, b]) is
                Ok(s) -> s
                Err(_) -> crash("invalid hex color")

        _ -> lower

spacing = |value|
    sides = parts(value, " ") |> List.map(|s| if s == "0px" then "0" else s)
    short =
        when sides is
            [top, right, bottom, left] if right == left ->
                if top != bottom then
                    [top, right, bottom]
                else if top == right then
                    [top]
                else
                    [top, right]

            _ -> sides
    Str.join_with(short, " ")

compact = |decl|
    value =
        when decl.property is
            "color" | "background-color" -> color(decl.value)
            "margin" | "padding" -> spacing(decl.value)
            _ -> decl.value
    { decl & value }

optimize = |rules, rule|
    selectors = List.map(rule.selectors, |s| Str.replace_each(s, " > ", ">"))
    declarations = List.map(rule.declarations, compact)
    when rules is
        [prev, .. as rest] if prev.declarations == declarations ->
            List.prepend(rest, { prev & selectors: List.concat(prev.selectors, selectors) })

        _ -> List.prepend(rules, { selectors, declarations })

render = |rule|
    body = List.map(rule.declarations, |decl| "${decl.property}:${decl.value}") |> Str.join_with(";")
    Str.join_with([Str.join_with(rule.selectors, ","), "{", body, "}"], "")

checksum : Str -> I64
checksum = |text|
    List.walk(Str.to_utf8(text), 0, |acc, byte| Num.rem(acc * 131 + Num.to_i64(byte), 1000000007))

main! = |args|
    rules =
        parts(Arg.display(at(args, 1)), "}")
        |> List.map(parse)
        |> List.walk([], optimize)
        |> List.reverse
    output = List.map(rules, render) |> Str.join_with("")
    Stdout.line!("${Num.to_str(List.len(rules))} ${Num.to_str(checksum(output))}")
