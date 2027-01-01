# Parse quoted records, join target hours and pivot outcomes by borough and agency.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

at : List a, U64 -> a
at = |xs, index|
    when List.get(xs, index) is
        Ok(x) -> x
        Err(_) -> crash("benchmark index out of bounds")

compare_bytes : List U8, List U8 -> [LT, EQ, GT]
compare_bytes = |a, b|
    when a is
        [] -> if List.is_empty(b) then EQ else LT
        [x, .. as xs] ->
            when b is
                [] -> GT
                [y, .. as ys] -> if x == y then compare_bytes(xs, ys) else Num.compare(x, y)

text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid UTF-8")

scan : List U8, Bool, List U8, List Str -> List Str
scan = |bytes, quoted, value, fields|
    when bytes is
        [] if quoted -> crash("unclosed CSV field")
        [] -> List.append(fields, text(value))
        [34, 34, .. as rest] if quoted -> scan(rest, quoted, List.append(value, 34), fields)
        [34, .. as rest] -> scan(rest, !quoted, value, fields)
        [44, .. as rest] if !quoted -> scan(rest, Bool.false, [], List.append(fields, text(value)))
        [c, .. as rest] -> scan(rest, quoted, List.append(value, c), fields)

row = |s| scan(Str.to_utf8(s), Bool.false, [], [])
hours = |s|
    when Str.to_i64(s) is
        Ok(n) -> n
        Err(_) -> crash("invalid hours")

service = |s|
    when row(s) is
        [kind, agency, target] -> (kind, { agency, target: hours(target) })
        _ -> crash("invalid service")

record = |total, target, elapsed|
    if elapsed == "" then
        { total & pending: total.pending + 1 }
    else
        n = hours(elapsed)
        if n <= target then
            { total & on_time: total.on_time + 1, hours: total.hours + n }
        else
            { total & late: total.late + 1, hours: total.hours + n }

summarize = |services, groups, line|
    when row(line) is
        [_, borough, kind, elapsed] ->
            when Dict.get(services, kind) is
                Err(_) -> groups
                Ok(rule) ->
                    key = "${borough}/${rule.agency}"
                    empty = { pending: 0i64, on_time: 0i64, late: 0i64, hours: 0i64 }
                    total = Dict.get(groups, key) |> Result.with_default(empty)
                    Dict.insert(groups, key, record(total, rule.target, elapsed))

        _ -> crash("invalid request")

render = |groups, key|
    when Dict.get(groups, key) is
        Ok(t) -> Str.join_with([key, Num.to_str(t.pending), Num.to_str(t.on_time), Num.to_str(t.late), Num.to_str(t.hours)], ",")
        Err(_) -> crash("missing group")

main! = |args|
    output =
        when Str.split_on(Arg.display(at(args, 1)), "\n\n") is
            [lookup, requests] ->
                services = Str.split_on(lookup, "\n") |> List.map(service) |> Dict.from_list
                groups =
                    Str.split_on(requests, "\n")
                    |> List.walk(Dict.empty({}), |acc, line| summarize(services, acc, line))
                Dict.keys(groups)
                |> List.sort_with(|a, b| compare_bytes(Str.to_utf8(a), Str.to_utf8(b)))
                |> List.map(|key| render(groups, key))
                |> Str.join_with(";")

            _ -> crash("expected two tables")
    Stdout.line!(output)
