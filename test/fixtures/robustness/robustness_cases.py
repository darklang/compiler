"""Equivalent Dark sources and independent answers for the optimization probes."""

from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Group:
    args: tuple[str, ...]
    answer: int | str
    variants: dict[str, list[tuple[str, str]]]

    def sources(self, name: str) -> dict[str, str]:
        direct = Path(__file__).with_name(f"{name}.dark").read_text()
        result = {"direct": direct}
        for label, edits in self.variants.items():
            source = direct
            for old, new in edits:
                if source.count(old) != 1:
                    raise ValueError(f"{name}/{label} needs exactly one occurrence of {old!r}")
                source = source.replace(old, new)
            if label in result or source in result.values():
                raise ValueError(f"Duplicate robustness variant {name}/{label}")
            result[label] = source
        return result


def digest(values, seed=0):
    for value in values:
        seed = (seed * 31 + value) % 1_000_000_007
    return seed


values = [i * 13 % 37 for i in range(1, 2049)]
buckets = [[x for x in values if x < 18], [x for x in values if x == 18], [x for x in values if x > 18]]
low = "    let low = Stdlib.List.filter(xs, fun x -> x < pivot) in"
equal = "    let equal = Stdlib.List.filter(xs, fun x -> x == pivot) in"
allocation = "occupy(0s64, n, Stdlib.List.repeat(n + 1s64, true))"
scan = "scan(Stdlib.String.toList(line), 0s64)"
line = "a~,b,,c," * 128
text = "abc0123456789XYZ" * 64
fields = "aa,bbb,,c," * 100
split = 'Stdlib.String.split(line, ",")'
lookup = "Stdlib.Option.withDefault(Stdlib.Dict.get(d, key), 0s64)"
put = "Stdlib.Dict.set(d, key, old + 1s64)"
callback = "fun acc i -> Stdlib.Dict.set(acc, i % width, i)"
header = "let index (rows:"
last = {i % 31: i for i in range(1, 2049)}
size = 24

# Tick i scores the reading generated at i + 1. The first reading is offline.
ticks = 4096
readings = [3 if i == ticks or (i + 1) % 7 == 0 else 3 * (i + 1) for i in range(1, ticks + 1)]
reading_arms = "| Sample(x) -> x | Offline(s) -> Stdlib.String.length(s)"
next_reading = 'if tick % 7s64 == 0s64 then Offline("off") else Sample(tick * 3s64)'

GROUPS = {
    "sum-join": Group((str(ticks),), sum(x * (2 - i % 2) for i, x in enumerate(readings, 1)), {
        "reversed-arms": [(reading_arms, "| Offline(s) -> Stdlib.String.length(s) | Sample(x) -> x")],
        "alias": [("let value = match state", "let current = state in\n        let value = match current")],
        "helper": [
            (next_reading, "readAt(tick)"),
            ("let score (", f"let readAt (tick: Int64) : Reading = {next_reading}\n\nlet score ("),
        ],
    }),
    "bitmap": Group(("2049",), 1024, {
        "named-buffer": [(allocation, "let flags = Stdlib.List.repeat(n + 1s64, true) in\n    occupy(0s64, n, flags)")],
        "named-size": [(allocation, "let size = n + 1s64 in\n    occupy(0s64, n, Stdlib.List.repeat(size, true))")],
        "helper-guard": [
            ("let occupy (", "let done (i: Int64) (n: Int64) : Bool = i >= n\n\nlet occupy ("),
            ("if i >= n then free", "if done(i, n) then free"),
        ],
        "flags-first": [
            ("occupy (i: Int64) (n: Int64) (flags: List<Bool>)", "occupy (flags: List<Bool>) (i: Int64) (n: Int64)"),
            ("occupy(i + 2s64, n, updated)", "occupy(updated, i + 2s64, n)"),
            (allocation, "occupy(Stdlib.List.repeat(n + 1s64, true), 0s64, n)"),
        ],
    }),
    "partition": Group(("2048",), sum(k * digest(xs) for k, xs in zip((1, 3, 7), buckets)), {
        "helper": [
            ("let buckets (", "let below (a: Int64) (b: Int64) : Bool = a < b\n\nlet buckets ("),
            ("x < pivot", "below(x, pivot)"),
        ],
        "flipped": [("x < pivot", "pivot > x"), ("x > pivot", "pivot < x"), ("x == pivot", "pivot == x")],
        "reordered": [(low + "\n" + equal, equal + "\n" + low)],
        "difference": [("x == pivot", "(x - pivot) == 0s64")],
    }),
    "map-fold": Group(("128",), 128 * sum(3 * i + 1 for i in range(1, 257)), {
        "alias": [("Stdlib.List.fold(ys,", "let values = ys in\n    Stdlib.List.fold(values,")],
        "helper": [
            ("let total (", "let scale (x: Int64) : Int64 = x * 3s64 + 1s64\n\nlet total ("),
            ("fun x -> x * 3s64 + 1s64", "fun x -> scale(x)"),
        ],
        "capture": [("x * 3s64 + 1s64", "x * 3s64 + seed - seed + 1s64")],
        "flipped": [("x * 3s64 + 1s64", "1s64 + 3s64 * x")],
    }),
    "string-scan": Group((line,), line.replace("~,", "").count(","), {
        "named-input": [(scan, "let chars = Stdlib.String.toList(line) in\n    scan(chars, 0s64)")],
        "named-text": [(scan, "let s = line in\n    scan(Stdlib.String.toList(s), 0s64)")],
        "pipeline": [(scan, "line |> Stdlib.String.toList |> scan(0s64)")],
        "reordered": [
            ("scan (chars: List<Char>) (count: Int64)", "scan (count: Int64) (chars: List<Char>)"),
            ("scan(rest, count + 1s64)", "scan(count + 1s64, rest)"),
            ("'~' :: _ :: rest -> scan(rest, count)", "'~' :: _ :: rest -> scan(count, rest)"),
            ("_ :: rest -> scan(rest, count)", "_ :: rest -> scan(count, rest)"),
            (scan, "scan(0s64, Stdlib.String.toList(line))"),
        ],
    }),
    "ascii-copy": Group((text, str(len(text) - 1)), text[1:-1], {
        "flipped": [("i >= stop", "stop <= i")],
        "increment": [("i + 1s64", "1s64 + i")],
        "named-byte": [("match Stdlib.Char", "let byte = read(s, i) in\n        match Stdlib.Char"),
                       ("fromInt64(read(s, i))", "fromInt64(byte)")],
        "named-chars": [("then Stdlib.String.fromList(Stdlib.List.reverse(acc))",
                         "then let chars = Stdlib.List.reverse(acc) in Stdlib.String.fromList(chars)")],
    }),
    "split-fold": Group((fields,), digest(map(len, fields.split(",")), 1), {
        "inline": [(f"let fields = {split} in\n    Stdlib.List.fold(fields,", f"Stdlib.List.fold({split},")],
        "alias": [("Stdlib.List.fold(fields,", "let xs = fields in\n    Stdlib.List.fold(xs,")],
        "named-seed": [("Stdlib.List.fold(fields, 1s64,", "let seed = 1s64 in\n    Stdlib.List.fold(fields, seed,")],
        "pipeline": [(split, 'line |> Stdlib.String.split(",")')],
    }),
    "dict-update": Group(("2048",), sum(i % 17 + 1 for i in range(1, 2049)), {
        "named-value": [(put, "let next = old + 1s64 in\n    Stdlib.Dict.set(d, key, next)")],
        "match": [(lookup, "(match Stdlib.Dict.get(d, key) with\n        | Some(x) -> x\n        | None -> 0s64)")],
        "pipeline": [(lookup, "Stdlib.Dict.get(d, key) |> Stdlib.Option.withDefault(0s64)")],
        "key-alias": [(put, "let k = key in\n    Stdlib.Dict.set(d, k, old + 1s64)")],
    }),
    "callbacks": Group(("2048",), sum((k + 1) * v for k, v in last.items()), {
        "binding": [("Stdlib.List.fold(rows, Dict { }, " + callback + ")",
                     "let add = " + callback + " in\n    Stdlib.List.fold(rows, Dict { }, add)")],
        "named-key": [(callback, "fun acc i -> let key = i % width in Stdlib.Dict.set(acc, key, i)")],
        "forward": [
            (header, "let build (xs: List<Int64>) (f: Dict<Int64, Int64> -> Int64 -> Dict<Int64, Int64>) : Dict<Int64, Int64> =\n    Stdlib.List.fold(xs, Dict { }, f)\n\n" + header),
            ("Stdlib.List.fold(rows, Dict { },", "build(rows,"),
        ],
        "named-input": [("Stdlib.List.fold(rows,", "let xs = rows in\n    Stdlib.List.fold(xs,")],
    }),
    "induction": Group(("100000",), 100000 * 199999, {
        "flipped": [("i >= n", "n <= i")],
        "inverted": [("if i >= n then acc\n    else sum", "if i < n then sum"), ("4s64 * i + 1s64))", "4s64 * i + 1s64)) else acc")],
        "reordered": [("4s64 * i + 1s64", "1s64 + i * 4s64")],
        "increment": [("i + 1s64, n", "1s64 + i, n")],
    }),
    "vector": Group((str(size),), sum((size + k + 1) * (k * size + i % size + 2)
                                       for i in range(1, 513) for k in range(size)), {
        "flipped": [("k >= n", "n <= k")],
        "row": [("row * n + k", "k + n * row")],
        "column": [("k * n + col", "col + n * k")],
        "named-offset": [("let x = at(a, row * n + k)", "let start = row * n in\n        let x = at(a, start + k)")],
    }),
}
