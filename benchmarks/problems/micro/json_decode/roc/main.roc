# Decode one typed coordinate array and check all three axes.
app [main!] { json: "https://github.com/lukewilliamboswell/roc-json/releases/download/0.13.0/RqendgZw5e1RsQa3kFhgtnMP8efWoqGRsAvubx4-zus.tar.br", pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import json.Json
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

Point : { x : F64, y : F64, z : F64 }
Document : { coordinates : List Point }

main! = |args|
    pair = "{\"x\":2.0,\"y\":0.5,\"z\":0.25},{\"z\":-0.5,\"x\":1.25,\"y\":3.0}"
    points = Str.join_with(List.repeat(pair, Num.to_u64(argument(args, 0))), ",")
    source = "{\"coordinates\":[${points}]}"
    doc : Document
    doc =
        when Decode.from_bytes(Str.to_utf8(source), Json.utf8) is
            Ok(value) -> value
            Err(_) -> crash("invalid coordinate document")
    total = List.walk(doc.coordinates, 0.0, |acc, p| acc + p.x + 2.0 * p.y + 4.0 * p.z)
    result : I64
    result = Num.round(total * 4.0)
    Stdout.line!(Num.to_str(result))
