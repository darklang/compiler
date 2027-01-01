# Render an ASCII revision using bidirectional Myers search and small-equality cleanup.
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

checksum : Str -> I64
checksum = |text|
    List.walk(Str.to_utf8(text), 0, |acc, byte| Num.rem(acc * 131 + Num.to_i64(byte), 1000000007))

to_text = |bytes|
    when Str.from_utf8(bytes) is
        Ok(s) -> s
        Err(_) -> crash("invalid UTF-8")

Span : List U8
Split : [Overlap I64 I64, Disjoint]
Frontier : Dict I64 I64
Edit : [Equal Span, Delete Span, Insert Span]
Chunk : [Unchanged Str, Change Str Str]

size = |s| Num.to_i64(List.len(s))
take = |s, n| List.take_first(s, Num.to_u64(n))
drop = |s, n| List.drop_first(s, Num.to_u64(n))
byte_at = |s, i, back| at(s, Num.to_u64(if back then size(s) - i - 1 else i))

advance : Span, Span, I64, I64, Bool -> I64
advance = |a, b, x, y, back|
    if x >= size(a) or y >= size(b) then
        x
    else if byte_at(a, x, back) != byte_at(b, y, back) then
        x
    else
        advance(a, b, x + 1, y + 1, back)

reach = |frontier, k|
    when Dict.get(frontier, k) is
        Ok(x) -> x
        Err(_) -> -1

# Exchange the two frontiers after each layer of diagonals.
bisect : Span, Span, I64, I64, Bool, Frontier, Frontier -> Split
bisect = |a, b, d, k, back, active, opposite|
    if d >= (size(a) + size(b) + 1) // 2 then
        Disjoint
    else if k > d then
        next = if back then d + 1 else d
        bisect(a, b, next, -next, !back, opposite, active)
    else
        left = reach(active, k - 1)
        right = reach(active, k + 1)
        start = if k == (-d) or (k != d and left < right) then right else left + 1
        x = advance(a, b, start, start - k, back)
        delta = size(a) - size(b)
        other = reach(opposite, delta - k)
        if x <= size(a) and x - k <= size(b) and (Num.rem(delta, 2) == 0) == back and other >= 0 and x + other >= size(a) then
            if back then Overlap(other, other - (delta - k)) else Overlap(x, x - k)
        else
            bisect(a, b, d, k + 2, back, Dict.insert(active, k, x), opposite)

diff : Span, Span, List Edit -> List Edit
diff = |a, b, tail|
    prefix = advance(a, b, 0, 0, Bool.false)
    l = drop(a, prefix)
    r = drop(b, prefix)
    suffix = advance(l, r, 0, 0, Bool.true)
    old = take(l, size(l) - suffix)
    fresh = take(r, size(r) - suffix)
    after = if suffix == 0 then tail else List.prepend(tail, Equal(drop(a, size(a) - suffix)))
    middle =
        if List.is_empty(old) and List.is_empty(fresh) then
            after
        else if List.is_empty(old) then
            List.prepend(after, Insert(fresh))
        else if List.is_empty(fresh) then
            List.prepend(after, Delete(old))
        else
            initial = Dict.single(1, 0)
            when bisect(old, fresh, 0, 0, Bool.false, initial, initial) is
                Disjoint -> List.prepend(List.prepend(after, Insert(fresh)), Delete(old))
                Overlap(x, y) ->
                    second = diff(drop(old, x), drop(fresh, y), after)
                    diff(take(old, x), take(fresh, y), second)
    if prefix == 0 then middle else List.prepend(middle, Equal(take(a, prefix)))

merge : List Chunk, Edit -> List Chunk
merge = |chunks, edit|
    when (edit, chunks) is
        (Equal(s), [Unchanged(t), .. as tail]) -> List.prepend(tail, Unchanged(Str.concat(t, to_text(s))))
        (Equal(s), _) -> List.prepend(chunks, Unchanged(to_text(s)))
        (Delete(s), [Change(a, b), .. as tail]) -> List.prepend(tail, Change(Str.concat(a, to_text(s)), b))
        (Delete(s), _) -> List.prepend(chunks, Change(to_text(s), ""))
        (Insert(s), [Change(a, b), .. as tail]) -> List.prepend(tail, Change(a, Str.concat(b, to_text(s))))
        (Insert(s), _) -> List.prepend(chunks, Change("", to_text(s)))

covers = |a, b, n| Str.count_utf8_bytes(a) >= n or Str.count_utf8_bytes(b) >= n

clean : List Chunk, Chunk -> List Chunk
clean = |acc, chunk|
    when (acc, chunk) is
        ([Unchanged(t), Change(a, b), .. as tail], Change(c, d)) ->
            n = Str.count_utf8_bytes(t)
            if covers(a, b, n) and covers(c, d, n) then
                clean(tail, Change("${a}${t}${c}", "${b}${t}${d}"))
            else
                List.prepend(acc, chunk)

        _ -> List.prepend(acc, chunk)

render = |chunk|
    when chunk is
        Unchanged(t) -> t
        Change(a, b) ->
            old = if a == "" then "" else "<del>${a}</del>"
            fresh = if b == "" then "" else "<ins>${b}</ins>"
            Str.concat(old, fresh)

main! = |args|
    n = Num.to_u64(argument(args, 0))
    before = Str.to_utf8(Str.join_with(List.repeat("Status X.Y\nRemove !!!\nAppend here\n", n), ""))
    after = Str.to_utf8(Str.join_with(List.repeat("Status A.B\nRemove \nAppend here+++\n", n), ""))
    diff(before, after, [])
    |> List.walk([], merge)
    |> List.reverse
    |> List.walk([], clean)
    |> List.reverse
    |> List.map(render)
    |> Str.join_with("")
    |> checksum
    |> Num.to_str
    |> Stdout.line!
