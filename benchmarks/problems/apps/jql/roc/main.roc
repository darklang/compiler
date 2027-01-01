# Parse a JSON document and project the fields selected by a JQL query.
app [main!] { values: "https://github.com/Enkidatron/roc-json-value/releases/download/0.0.2/VXTTp0a_zFOaCYmWN480h81mUTvQ40zRDuSSqn_WS9A.tar.br", json: "https://github.com/lukewilliamboswell/roc-json/releases/download/0.13.0/RqendgZw5e1RsQa3kFhgtnMP8efWoqGRsAvubx4-zus.tar.br", pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import json.Json
import values.Value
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

at : List a, U64 -> a
at = |xs, index|
    when List.get(xs, index) is
        Ok(x) -> x
        Err(_) -> crash("benchmark index out of bounds")

range : I64 -> List I64
range = |n| List.range({ start: At(0), end: Before(n) })

checksum : Str -> I64
checksum = |source|
    List.walk(Str.to_utf8(source), 0, |acc, byte| Num.rem(acc * 131 + Num.to_i64(byte), 1000000007))

to_text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid UTF-8")

Step : [Key Str, BeginPipe, EndPipe]

parse : List Str, List Step -> List Step
parse = |parts, steps|
    when parts is
        [""] -> steps
        ["<|"] -> List.append(steps, EndPipe)
        ["", key, .. as rest] -> parse(rest, List.append(steps, Key(key)))
        ["|>", key, .. as rest] -> parse(rest, List.append(List.append(steps, BeginPipe), Key(key)))
        _ -> crash("invalid field or pipe operator")

lookup = |object, key|
    when Value.decode_val(object, Value.field(Value.value, key)) is
        Ok(item) -> item
        Err(_) -> crash("unknown field")

evaluate : List Step, Value.Value, Bool -> Value.Value
evaluate = |steps, value, piped|
    when steps is
        [] -> if piped then crash("unclosed pipe") else value
        [BeginPipe, .. as rest] -> evaluate(rest, value, Bool.true)
        [EndPipe, .. as rest] -> evaluate(rest, value, Bool.false)
        [Key(key), .. as rest] ->
            next = if piped then
                when Value.decode_val(value, Value.list(Value.value)) is
                    Ok(items) -> Value.from_list(items, |item| lookup(item, key))
                    Err(_) -> crash("expected an array")
            else
                lookup(value, key)
            evaluate(rest, next, piped)

repository = |i|
    id = Num.to_str(i)
    "{\"id\":${id},\"name\":\"repo-${id}\",\"owner\":{\"login\":\"user-${id}\"}}"

main! = |args|
    rows = Str.join_with(List.map(range(argument(args, 0)), repository), ",")
    source = "{\"items\":[${rows}]}"
    query = Arg.display(at(args, 2))
    doc =
        when Value.decode_str(source, Value.value) is
            Ok(root) -> root
            Err(_) -> crash("invalid JSON")
    columns = List.map(
        Str.split_on(query, ","),
        |group|
            evaluate(parse(Str.split_on(group, "\""), []), doc, Bool.false),
    )
    output =
        when columns is
            [single] -> single
            _ -> Value.from_list_val(columns)
    Encode.to_bytes(output, Json.utf8) |> to_text |> checksum |> Num.to_str |> Stdout.line!
