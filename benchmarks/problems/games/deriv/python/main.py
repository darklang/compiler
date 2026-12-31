"""Differentiate x^x repeatedly with Roc's constant gathering and reassociation rules."""
import sys


def combine(op, a, b):
    identity = 0 if op == "+" else 1
    if isinstance(a, int) and isinstance(b, int):
        return a + b if op == "+" else a * b
    if op == "*" and (a == 0 or b == 0):
        return 0
    if a == identity:
        return b
    if b == identity:
        return a
    if isinstance(b, int):
        return combine(op, b, a)
    if b[0] == op and isinstance(b[1], int):
        if isinstance(a, int):
            return combine(op, combine(op, a, b[1]), b[2])
        return combine(op, b[1], combine(op, a, b[2]))
    if isinstance(a, tuple) and a[0] == op:
        return combine(op, a[1], combine(op, a[2], b))
    return op, a, b


def add(a, b):
    return combine("+", a, b)


def mul(a, b):
    return combine("*", a, b)


def derivative(expr):
    if isinstance(expr, int):
        return 0
    if expr == "x":
        return 1
    if expr[0] == "ln":
        return mul(derivative(expr[1]), ("^", expr[1], -1))
    op, f, g = expr
    if op == "+":
        return add(derivative(f), derivative(g))
    if op == "*":
        return add(mul(f, derivative(g)), mul(g, derivative(f)))
    return mul(expr, add(mul(mul(g, derivative(f)), ("^", f, -1)),
                         mul(("ln", f), derivative(g))))


def count(expr):
    return sum(map(count, expr[1:])) if isinstance(expr, tuple) else 1


expr = ("^", "x", "x")
for _ in range(int(sys.argv[1])):
    expr = derivative(expr)
print(count(expr))
