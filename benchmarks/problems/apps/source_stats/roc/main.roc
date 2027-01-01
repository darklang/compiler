# Count source lines by language, tracking quoted text and block comments.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

input = |args|
    when List.get(args, 1) is
        Ok(arg) -> Arg.display(arg)
        Err(_) -> crash("missing input")

compare_bytes : List U8, List U8 -> [LT, EQ, GT]
compare_bytes = |a, b|
    when a is
        [] -> if List.is_empty(b) then EQ else LT
        [x, .. as xs] ->
            when b is
                [] -> GT
                [y, .. as ys] -> if x == y then compare_bytes(xs, ys) else Num.compare(x, y)

Mode : [Plain, Block, Quoted U8]
Kind : [Blank, Comment, Code]

scan : Bool, List U8, Mode, Kind -> (Bool, Kind)
scan = |python, chars, mode, kind|
    comment = if kind == Code then Code else Comment
    when (mode, chars) is
        (_, []) -> (mode == Block, kind)
        (Block, [42, 47, .. as rest]) -> scan(python, rest, Plain, kind)
        (Block, [_, .. as rest]) -> scan(python, rest, Block, kind)
        (Quoted(_), [92, _, .. as rest]) -> scan(python, rest, mode, kind)
        (Quoted(q), [c, .. as rest]) -> scan(python, rest, if c == q then Plain else mode, kind)
        (Plain, [c, .. as rest]) if c == 32 or c == 9 -> scan(python, rest, Plain, kind)
        (Plain, [35, ..]) if python -> (Bool.false, comment)
        (Plain, [47, 47, ..]) if !python -> (Bool.false, comment)
        (Plain, [47, 42, .. as rest]) if !python -> scan(python, rest, Block, comment)
        (Plain, [c, .. as rest]) if c == 34 or c == 39 -> scan(python, rest, Quoted(c), Code)
        (Plain, [_, .. as rest]) -> scan(python, rest, Plain, Code)

count_line = |python, state, line|
    (inside, c) = state
    (next, kind) = scan(python, Str.to_utf8(line), if inside then Block else Plain, if inside then Comment else Blank)
    updated =
        when kind is
            Blank -> { c & blanks: c.blanks + 1 }
            Comment -> { c & comments: c.comments + 1 }
            Code -> { c & code: c.code + 1 }
    (next, updated)

count_file = |groups, file|
    when Str.split_on(file, "\n") is
        [] -> crash("missing path")
        [path, .. as lines] ->
            language =
                if Str.ends_with(path, ".py") then
                    "Python"
                else if Str.ends_with(path, ".js") then
                    "JavaScript"
                else if Str.ends_with(path, ".rs") then
                    "Rust"
                else
                    crash("unknown extension")
            empty = { files: 0u64, code: 0u64, comments: 0u64, blanks: 0u64 }
            total = Dict.get(groups, language) |> Result.with_default(empty)
            (_, updated) = List.walk(lines, (Bool.false, total), |state, line| count_line(language == "Python", state, line))
            Dict.insert(groups, language, { updated & files: updated.files + 1 })

render = |groups, name|
    when Dict.get(groups, name) is
        Ok(c) -> Str.join_with([name, Num.to_str(c.files), Num.to_str(c.code), Num.to_str(c.comments), Num.to_str(c.blanks)], ",")
        Err(_) -> crash("missing language")

main! = |args|
    groups = Str.split_on(input(args), "\n@@\n") |> List.walk(Dict.empty({}), count_file)
    Dict.keys(groups)
    |> List.sort_with(|a, b| compare_bytes(Str.to_utf8(a), Str.to_utf8(b)))
    |> List.map(|name| render(groups, name))
    |> Str.join_with(";")
    |> Stdout.line!
