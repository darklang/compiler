# Minify flat JavaScript functions by folding products and shortening local names.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

input = |args|
    when List.get(args, 1) is
        Ok(arg) -> Arg.display(arg)
        Err(_) -> crash("missing input")

text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid input")

quoted : List U8, List U8 -> (Str, List U8)
quoted = |chars, acc|
    when chars is
        [] -> crash("unterminated string")
        [34, .. as rest] -> (text(List.append(acc, 34)), rest)
        [92, c, .. as rest] -> quoted(rest, List.append(List.append(acc, 92), c))
        [c, .. as rest] -> quoted(rest, List.append(acc, c))

flush = |word, tokens|
    if List.is_empty(word) then tokens else List.append(tokens, text(word))

lex : List U8, List U8, List Str -> List Str
lex = |chars, word, tokens|
    when chars is
        [] | [47, 47, ..] -> flush(word, tokens)
        [34, .. as rest] ->
            (literal, tail) = quoted(rest, [34])
            lex(tail, [], List.append(flush(word, tokens), literal))

        [c, .. as rest] ->
            when c is
                32 | 9 | 44 | 40 | 41 | 123 | 59 -> lex(rest, [], flush(word, tokens))
                61 | 42 | 43 | 125 -> lex(rest, [], List.append(flush(word, tokens), text([c])))
                _ -> lex(rest, List.append(word, c), tokens)

bind = |ctx, name|
    if ctx.next >= 26 then
        crash("too many locals")
    else
        short = text([97 + ctx.next])
        { ctx & names: Dict.insert(ctx.names, name, short), next: ctx.next + 1 }

resolve = |names, token| Dict.get(names, token) |> Result.with_default(token)
expression = |names, tokens| List.map(tokens, |t| resolve(names, t)) |> Str.join_with("")
emit = |ctx, part| { ctx & output: List.append(ctx.output, part) }

constant = |tokens|
    when tokens is
        [a, "*", b] ->
            when (Str.to_i64(a), Str.to_i64(b)) is
                (Ok(x), Ok(y)) -> Folded(Num.to_str(x * y))
                _ -> Dynamic

        _ -> Dynamic

transform = |ctx, line|
    when lex(Str.to_utf8(line), [], []) is
        [] -> ctx
        ["function", name, .. as args] ->
            fresh = { ctx & names: Dict.empty({}), next: 0 }
            bound = List.walk(args, fresh, bind)
            params = List.map(args, |arg| resolve(bound.names, arg)) |> Str.join_with(",")
            emit(bound, "function ${name}(${params}){")

        ["const", name, "=", .. as tokens] ->
            when constant(tokens) is
                Folded(value) -> { ctx & names: Dict.insert(ctx.names, name, value) }
                Dynamic ->
                    bound = bind(ctx, name)
                    local = resolve(bound.names, name)
                    value = expression(ctx.names, tokens)
                    emit(bound, "const ${local}=${value};")

        ["return", .. as tokens] ->
            value = expression(ctx.names, tokens)
            emit(ctx, "return ${value}")

        ["}"] -> emit(ctx, "}")
        _ -> crash("unsupported statement")

main! = |args|
    start = { names: Dict.empty({}), next: 0u8, output: [] }
    ctx = Str.split_on(input(args), "\n") |> List.walk(start, transform)
    bytes = Str.join_with(ctx.output, "") |> Str.to_utf8
    checksum = List.walk(bytes, 0u64, |acc, b| (acc * 131 + Num.to_u64(b)) % 1000000007)
    Stdout.line!("${Num.to_str(List.len(bytes))} ${Num.to_str(checksum)}")
