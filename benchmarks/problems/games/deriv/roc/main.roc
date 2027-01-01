# Differentiate x^x using the simplifying constructors from Roc deriv. See IMPLEMENTATIONS.md.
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

Expr : [Val I64, X, Add Expr Expr, Mul Expr Expr, Pow Expr Expr, Ln Expr]

add : Expr, Expr -> Expr
add = |a, b|
    when Pair(a, b) is
        Pair(Val(n), Val(m)) ->
            Val((n + m))

        Pair(Val(0), f) ->
            f

        Pair(f, Val(0)) ->
            f

        Pair(f, Val(n)) ->
            add(Val(n), f)

        Pair(Val(n), Add(Val(m), f)) ->
            add(Val((n + m)), f)

        Pair(f, Add(Val(n), g)) ->
            add(Val(n), add(f, g))

        Pair(Add(f, g), h) ->
            add(f, add(g, h))

        Pair(f, g) ->
            Add(f, g)

mul : Expr, Expr -> Expr
mul = |a, b|
    when Pair(a, b) is
        Pair(Val(n), Val(m)) ->
            Val((n * m))

        Pair(Val(0), _) ->
            Val(0)

        Pair(_, Val(0)) ->
            Val(0)

        Pair(Val(1), f) ->
            f

        Pair(f, Val(1)) ->
            f

        Pair(f, Val(n)) ->
            mul(Val(n), f)

        Pair(Val(n), Mul(Val(m), f)) ->
            mul(Val((n * m)), f)

        Pair(f, Mul(Val(n), g)) ->
            mul(Val(n), mul(f, g))

        Pair(Mul(f, g), h) ->
            mul(f, mul(g, h))

        Pair(f, g) ->
            Mul(f, g)

derivative : Expr -> Expr
derivative = |expr|
    when expr is
        Val(_) -> Val(0)
        X -> Val(1)
        Add(f, g) -> add(derivative(f), derivative(g))
        Mul(f, g) -> add(mul(f, derivative(g)), mul(g, derivative(f)))
        Pow(f, g) ->
            base = mul(mul(g, derivative(f)), Pow(f, Val(-1)))
            mul(expr, add(base, mul(Ln(f), derivative(g))))

        Ln(f) -> mul(derivative(f), Pow(f, Val(-1)))

count : Expr -> I64
count = |expr|
    when expr is
        Val(_) -> 1
        X -> 1
        Add(f, g) -> count(f) + count(g)
        Mul(f, g) -> count(f) + count(g)
        Pow(f, g) -> count(f) + count(g)
        Ln(f) -> count(f)

nth : I64, Expr -> Expr
nth = |order, expr| if order == 0 then expr else nth(order - 1, derivative(expr))

main! = |args|
    nth(argument(args, 0), Pow(X, X)) |> count |> Num.to_str |> Stdout.line!
