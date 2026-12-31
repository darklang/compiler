# Encode one padded Base64 vector and compare the entire output.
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

text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid UTF-8")

digit : U8 -> U8
digit = |n|
    if n < 26 then
        'A' + n
    else if n < 52 then
        'a' + (n - 26)
    else if n < 62 then
        '0' + (n - 52)
    else if n == 62 then
        '+'
    else
        '/'

# RFC 4648 groups three bytes into four six-bit indices.
encode : List U8, List U8 -> Str
encode = |bytes, out|
    when bytes is
        [a, b, c, .. as rest] ->
            next =
                out
                |> List.append(digit(a // 4))
                |> List.append(digit(Num.rem(a, 4) * 16 + b // 16))
                |> List.append(digit(Num.rem(b, 16) * 4 + c // 64))
                |> List.append(digit(Num.rem(c, 64)))
            encode(rest, next)

        [a, b] ->
            text(List.concat(out, [digit(a // 4), digit(Num.rem(a, 4) * 16 + b // 16), digit(Num.rem(b, 16) * 4), '=']))

        [a] ->
            text(List.concat(out, [digit(a // 4), digit(Num.rem(a, 4) * 16), '=', '=']))

        [] -> text(out)

main! = |args|
    blocks = Num.to_u64(argument(args, 0))
    raw = Str.to_utf8(Str.concat(Str.join_with(List.repeat("Dark!#$%1234", blocks), ""), "x"))
    encoded = Str.concat(Str.join_with(List.repeat("RGFyayEjJCUxMjM0", blocks), ""), "eA==")
    if encode(raw, []) == encoded then
        Stdout.line!(Num.to_str(List.len(raw)))
    else
        crash("Base64 encode mismatch")
