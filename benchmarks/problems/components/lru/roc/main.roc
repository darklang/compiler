# Promote and evict LRU entries while consuming two deterministic key streams.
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

Link : [End, Key I64]
Links : { older : Link, newer : Link }
Cache : { first : Link, last : Link, entries : Dict I64 Links }

links : Dict I64 Links, I64 -> Links
links = |entries, key|
    when Dict.get(entries, key) is
        Ok(node) -> node
        Err(_) -> crash("broken LRU link")

unlink : Cache, I64, Links -> Cache
unlink = |cache, key, node|
    entries = Dict.remove(cache.entries, key)
    (first, left) =
        when node.older is
            End -> (node.newer, entries)
            Key(k) ->
                prev = links(entries, k)
                (cache.first, Dict.insert(entries, k, { prev & newer: node.newer }))
    (last, both) =
        when node.newer is
            End -> (node.older, left)
            Key(k) ->
                next = links(left, k)
                (cache.last, Dict.insert(left, k, { next & older: node.older }))
    { first, last, entries: both }

push : Cache, I64 -> Cache
push = |cache, key|
    (first, entries) =
        when cache.last is
            End -> (Key(key), cache.entries)
            Key(k) ->
                prev = links(cache.entries, k)
                (cache.first, Dict.insert(cache.entries, k, { prev & newer: Key(key) }))
    node = { older: cache.last, newer: End }
    { first, last: Key(key), entries: Dict.insert(entries, key, node) }

put : Cache, I64, I64 -> Cache
put = |cache, capacity, key|
    when Dict.get(cache.entries, key) is
        Ok(node) -> push(unlink(cache, key, node), key)
        Err(_) ->
            if Dict.len(cache.entries) < Num.to_u64(capacity) then
                push(cache, key)
            else
                when cache.first is
                    Key(k) -> push(unlink(cache, k, links(cache.entries, k)), key)
                    End -> crash("full cache has no oldest entry")

advance : I64 -> I64
advance = |seed| Num.rem(seed * 1103515245 + 12345, 2147483648)

process : Cache, I64, I64, I64, I64, I64 -> I64
process = |cache, capacity, remaining, a, b, hits|
    if remaining == 0 then
        hits
    else
        x = advance(a)
        y = advance(b)
        updated = put(cache, capacity, Num.rem(x, capacity * 10))
        key = Num.rem(y, capacity * 10)
        when Dict.get(updated.entries, key) is
            Err(_) -> process(updated, capacity, remaining - 1, x, y, hits)
            Ok(node) ->
                touched = push(unlink(updated, key, node), key)
                process(touched, capacity, remaining - 1, x, y, hits + 1)

main! = |args|
    requests = argument(args, 1)
    empty = { first: End, last: End, entries: Dict.empty({}) }
    hits = process(empty, argument(args, 0), requests, 0, 1, 0)
    Stdout.line!(Str.join_with([Num.to_str(hits), Num.to_str(requests - hits)], " "))
