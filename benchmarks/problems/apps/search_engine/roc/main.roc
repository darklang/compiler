# Build an inverted index and rank Boolean search results.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

at : List a, U64 -> a
at = |xs, index|
    when List.get(xs, index) is
        Ok(x) -> x
        Err(_) -> crash("benchmark index out of bounds")

Hit : { doc : U64, score : U64 }
Index : Dict Str (List Hit)
Op : [Union, Intersect, Exclude]

postings : Index, Str -> List Hit
postings = |index, term| Dict.get(index, term) |> Result.with_default([])

add_field : Index, U64, U64, Str -> Index
add_field = |index, doc, weight, field|
    words = Str.split_on(Str.with_ascii_lowercased(field), " ")
    List.walk(
        words,
        index,
        |acc, term|
            hits = postings(acc, term)
            updated =
                when hits is
                    [hit, .. as rest] if hit.doc == doc -> List.prepend(rest, { hit & score: hit.score + weight })
                    _ -> List.prepend(hits, { doc, score: weight })
            Dict.insert(acc, term, updated),
    )

add_document = |index, entry|
    (doc, row) = entry
    when Str.split_on(row, "\t") is
        [title, body] -> add_field(index, doc, 3, title) |> add_field(doc, 1, body)
        _ -> crash("missing document field")

merge : Op, List Hit, List Hit -> List Hit
merge = |op, left, right|
    when left is
        [] -> if op == Union then right else []
        [a, .. as xs] ->
            when right is
                [] -> if op == Intersect then [] else left
                [b, .. as ys] ->
                    if a.doc == b.doc then
                        rest = merge(op, xs, ys)
                        if op == Exclude then rest else List.prepend(rest, { a & score: a.score + b.score })
                    else if a.doc > b.doc then
                        rest = merge(op, xs, right)
                        if op == Intersect then rest else List.prepend(rest, a)
                    else
                        rest = merge(op, left, ys)
                        if op == Union then List.prepend(rest, b) else rest

search : Index, Str -> Str
search = |index, query|
    weighted = |term|
        hits = postings(index, term)
        weight = 10000 // (1 + List.len(hits))
        List.map(hits, |hit| { hit & score: hit.score * weight })
    clause = |text|
        when Str.split_on(text, " ") is
            [] -> []
            [first, .. as terms] ->
                List.walk(
                    terms,
                    weighted(first),
                    |hits, term|
                        when Str.split_on(term, "-") is
                            ["", excluded] -> merge(Exclude, hits, postings(index, excluded))
                            _ -> merge(Intersect, hits, weighted(term)),
                )
    matches =
        Str.with_ascii_lowercased(query)
        |> Str.split_on("|")
        |> List.map(clause)
        |> List.walk([], |hits, group| merge(Union, hits, group))
    compare = |a, b|
        if a.score == b.score then Num.compare(a.doc, b.doc) else Num.compare(b.score, a.score)
    best =
        List.sort_with(matches, compare)
        |> List.take_first(5)
        |> List.map(|hit| "${Num.to_str(hit.doc)}:${Num.to_str(hit.score)}")
        |> Str.join_with(",")
    "${Num.to_str(List.len(matches))}[${best}]"

main! = |args|
    index =
        Arg.display(at(args, 1))
        |> Str.split_on("\n")
        |> List.map_with_index(|row, i| (i, row))
        |> List.walk(Dict.empty({}), add_document)
    Arg.display(at(args, 2))
    |> Str.split_on(";")
    |> List.map(|query| search(index, query))
    |> Str.join_with(";")
    |> Stdout.line!
