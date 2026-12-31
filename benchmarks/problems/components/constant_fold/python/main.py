"""Reassociate and fold Roc c_fold's generated addition trees, retaining variable leaves."""
import sys


def build(d, v):
    if not d:
        return v or None
    return build(d - 1, v + 1), build(d - 1, max(v - 1, 0))


def append(a, b):
    return (a[0], append(a[1], b)) if isinstance(a, tuple) else (a, b)


def reassociate(e):
    return append(reassociate(e[0]), reassociate(e[1])) if isinstance(e, tuple) else e


def fold(e):
    if not isinstance(e, tuple):
        return e
    a, b = fold(e[0]), fold(e[1])
    if isinstance(a, int):
        if isinstance(b, int):
            return a + b
        if isinstance(b, tuple):
            x, y = b
            if isinstance(x, int):
                return a + x, y
            if isinstance(y, int):
                return a + y, x
    return a, b


def evaluate(e):
    return evaluate(e[0]) + evaluate(e[1]) if isinstance(e, tuple) else (e or 0)


def leaves(e):
    return leaves(e[0]) + leaves(e[1]) if isinstance(e, tuple) else 1


depth, runs = map(int, sys.argv[1:])
sys.setrecursionlimit((1 << depth) + 100)
total = 0
for _ in range(runs):
    expr = build(depth, 1)
    before = evaluate(expr)
    after = fold(reassociate(expr))
    assert evaluate(after) == before
    total += before * 1000003 + leaves(after)
print(total)
