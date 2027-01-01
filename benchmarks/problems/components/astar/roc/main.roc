# Search open and sealed grids using Manhattan distance and a binary min-heap.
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

at : List a, U64 -> a
at = |xs, index|
    when List.get(xs, index) is
        Ok(x) -> x
        Err(_) -> crash("benchmark index out of bounds")

Entry : { score : I64, cell : I64 }
Heap : List Entry
Search : { heap : Heap, distance : Dict I64 I64 }

earlier : Entry, Entry -> Bool
earlier = |a, b| a.score < b.score or (a.score == b.score and a.cell < b.cell)

rise : Heap, U64, Entry -> Heap
rise = |heap, i, entry|
    if i == 0 then
        List.set(heap, i, entry)
    else
        parent = (i - 1) // 2
        other = at(heap, parent)
        if earlier(entry, other) then
            rise(List.set(heap, i, other), parent, entry)
        else
            List.set(heap, i, entry)

push = |heap, entry|
    size = List.len(heap)
    rise(List.append(heap, entry), size, entry)

sink : Heap, U64, Entry -> Heap
sink = |heap, i, entry|
    left = 2 * i + 1
    right = left + 1
    if left >= List.len(heap) then
        List.set(heap, i, entry)
    else
        child = if right < List.len(heap) and earlier(at(heap, right), at(heap, left)) then right else left
        other = at(heap, child)
        if earlier(other, entry) then
            sink(List.set(heap, i, other), child, entry)
        else
            List.set(heap, i, entry)

pop = |heap|
    last = at(heap, List.len(heap) - 1)
    if List.len(heap) == 1 then [] else sink(List.drop_last(heap, 1), 0, last)

heuristic = |n, cell| 2 * (n - 1) - Num.rem(cell, n) - cell // n

relax : Search, I64, I64, I64, I64, Bool -> Search
relax = |state, n, x, y, cost, closed|
    gap = if Num.rem(x, 10) == 2 then n - 1 else 0
    if x < 0 or y < 0 or x >= n or y >= n then
        state
    else if Num.rem(x, 5) == 2 and x < n - 1 and (closed or y != gap) then
        state
    else
        cell = y * n + x
        when Dict.get(state.distance, cell) is
            Ok(old) if old <= cost -> state
            _ ->
                entry = { cell, score: cost + heuristic(n, cell) }
                { heap: push(state.heap, entry), distance: Dict.insert(state.distance, cell, cost) }

search : Search, I64, Bool -> [Found I64, Unreachable]
search = |state, n, closed|
    if List.is_empty(state.heap) then
        Unreachable
    else
        { score, cell } = at(state.heap, 0)
        rest = { state & heap: pop(state.heap) }
        cost = score - heuristic(n, cell)
        if cell == n * n - 1 then
            Found(cost)
        else if Dict.get(state.distance, cell) != Ok(cost) then
            search(rest, n, closed)
        else
            x = Num.rem(cell, n)
            y = cell // n
            next =
                rest
                |> relax(n, x - 1, y, cost + 1, closed)
                |> relax(n, x + 1, y, cost + 1, closed)
                |> relax(n, x, y - 1, cost + 1, closed)
                |> relax(n, x, y + 1, cost + 1, closed)
            search(next, n, closed)

solve = |n, closed|
    start = { cell: 0, score: heuristic(n, 0) }
    state = { heap: [start], distance: Dict.single(0, 0) }
    when search(state, n, closed) is
        Found(cost) -> Num.to_str(cost)
        Unreachable -> "unreachable"

main! = |args|
    n = argument(args, 0)
    Stdout.line!(Str.join_with([solve(n, Bool.false), solve(n, Bool.true)], " "))
