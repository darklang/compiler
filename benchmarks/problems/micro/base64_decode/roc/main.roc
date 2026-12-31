# Decode one padded Base64 vector and compare the entire output.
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

digit : U8 -> U8
digit = |c|
    if c >= 'A' and c <= 'Z' then
        c - 'A'
    else if c >= 'a' and c <= 'z' then
        c - 'a' + 26
    else if c >= '0' and c <= '9' then
        c - '0' + 52
    else if c == '+' then
        62
    else if c == '/' then
        63
    else
        crash("invalid Base64 character")

# Padding is legal only in the final group. Reject nonzero trailing bits.
decode : List U8, List U8 -> List U8
decode = |input, out|
    when input is
        [] -> out
        [a, b, c, d, .. as rest] ->
            x = digit(a)
            y = digit(b)
            first = List.append(out, x * 4 + y // 16)
            if c == '=' then
                if d == '=' and List.is_empty(rest) and Num.rem(y, 16) == 0 then
                    first
                else
                    crash("invalid Base64 padding")
            else
                z = digit(c)
                second = List.append(first, Num.rem(y, 16) * 16 + z // 4)
                if d == '=' then
                    if List.is_empty(rest) and Num.rem(z, 4) == 0 then
                        second
                    else
                        crash("invalid Base64 padding")
                else
                    decode(rest, List.append(second, Num.rem(z, 4) * 64 + digit(d)))

        _ -> crash("incomplete Base64 group")

main! = |args|
    blocks = Num.to_u64(argument(args, 0))
    raw = Str.to_utf8(Str.concat(Str.join_with(List.repeat("Dark!#$%1234", blocks), ""), "x"))
    encoded = Str.concat(Str.join_with(List.repeat("RGFyayEjJCUxMjM0", blocks), ""), "eA==")
    bytes = decode(Str.to_utf8(encoded), [])
    if bytes == raw then
        Stdout.line!(Num.to_str(List.len(bytes)))
    else
        crash("Base64 decode mismatch")
