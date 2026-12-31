# Index words by low then high nibble and check exact frequencies plus one miss.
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

Trie : [Empty, Node I64 (List Trie)]

slot : List U8, U64 -> U64
slot = |bytes, depth|
    byte = Num.to_u64(at(bytes, depth // 2))
    if Num.rem(depth, 2) == 0 then Num.rem(byte, 16) else byte // 16

insert : Trie, List U8, U64 -> Trie
insert = |trie, bytes, depth|
    (count, children) =
        when trie is
            Empty -> (0, List.repeat(Empty, 16))
            Node(n, slots) -> (n, slots)
    if depth == 2 * List.len(bytes) then
        Node(count + 1, children)
    else
        i = slot(bytes, depth)
        updated = insert(at(children, i), bytes, depth + 1)
        Node(count, List.set(children, i, updated))

frequency : Trie, List U8, U64 -> I64
frequency = |trie, bytes, depth|
    when trie is
        Empty -> 0
        Node(count, children) ->
            if depth == 2 * List.len(bytes) then
                count
            else
                frequency(at(children, slot(bytes, depth)), bytes, depth + 1)

word = |i| Str.to_utf8(Str.concat("word", Num.to_str(i)))

build : Trie, I64, I64 -> Trie
build = |trie, n, vocabulary|
    if n == 0 then
        trie
    else
        next = insert(trie, word(Num.rem(n * 31, vocabulary)), 0)
        build(next, n - 1, vocabulary)

query : Trie, I64, I64 -> I64
query = |trie, i, acc|
    if i < 0 then
        acc
    else
        count = frequency(trie, word(i), 0)
        query(trie, i - 1, Num.rem(acc * 131 + count, 1000000007))

main! = |args|
    vocabulary = argument(args, 1)
    trie = build(Empty, argument(args, 0), vocabulary)
    Stdout.line!(Num.to_str(query(trie, vocabulary, 1)))
