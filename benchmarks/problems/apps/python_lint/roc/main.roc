# Resolve imports and locals in Python arithmetic functions and report unused bindings.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

input = |args|
    when List.get(args, 1) is
        Ok(arg) -> Arg.display(arg)
        Err(_) -> crash("missing input")

Scope : { bindings : List { name : Str, line : U64, code : Str }, used : Dict Str Bool }

empty : Scope
empty = { bindings: [], used: Dict.empty({}) }

tokens = |line|
    when Str.split_on(line, "#") is
        [] -> []
        [code, ..] ->
            bytes =
                Str.to_utf8(code)
                |> List.map(
                    |b|
                        when b is
                            40 | 41 | 44 | 58 | 43 | 42 | 9 -> 32
                            _ -> b,
                )
            when Str.from_utf8(bytes) is
                Ok(text) -> Str.split_on(text, " ") |> List.keep_if(|word| word != "")
                Err(_) -> crash("invalid source")

bind = |scope, name, line, code|
    { bindings: List.append(scope.bindings, { name, line, code }), used: Dict.insert(scope.used, name, Bool.false) }

report = |messages, line, code, name|
    List.append(messages, "${Num.to_str(line)}:${code}:${name}")

unused = |scope, messages|
    List.walk(
        scope.bindings,
        messages,
        |acc, b|
            when Dict.get(scope.used, b.name) is
                Ok(used) -> if used then acc else report(acc, b.line, b.code, b.name)
                Err(_) -> crash("unregistered binding"),
    )

mark = |scope, name| { scope & used: Dict.insert(scope.used, name, Bool.true) }

resolve = |state, line, name|
    when Str.to_i64(name) is
        Ok(_) -> state
        Err(_) ->
            if Dict.contains(state.locals.used, name) then
                { state & locals: mark(state.locals, name) }
            else if Dict.contains(state.imports.used, name) then
                { state & imports: mark(state.imports, name) }
            else
                { state & diagnostics: report(state.diagnostics, line, "F821", name) }

lint = |state, entry|
    (line, source) = entry
    read = |acc, name| resolve(acc, line, name)
    when tokens(source) is
        [] -> state
        ["import", name] | ["from", _, "import", name] ->
            { state & imports: bind(state.imports, name, line, "F401") }

        ["def", _, .. as args] ->
            locals = List.walk(args, empty, |acc, arg| bind(acc, arg, line, "ARG001"))
            { state & locals, diagnostics: unused(state.locals, state.diagnostics) }

        ["return", .. as expr] -> List.walk(expr, state, read)
        [name, "=", .. as expr] ->
            next = List.walk(expr, state, read)
            { next & locals: bind(next.locals, name, line, "F841") }

        _ -> crash("unsupported statement")

main! = |args|
    initial = { imports: empty, locals: empty, diagnostics: [] }
    state =
        Str.split_on(input(args), "\n")
        |> List.map_with_index(|source, i| (i + 1, source))
        |> List.walk(initial, lint)
    messages = unused(state.imports, unused(state.locals, state.diagnostics))
    Stdout.line!(Str.join_with(messages, ";"))
