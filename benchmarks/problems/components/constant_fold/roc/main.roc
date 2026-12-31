# Reassociate and fold one addition tree, adapted from Roc c_fold. See IMPLEMENTATIONS.md.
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

Expr : [Add Expr Expr, Val I64, Var]

build : I64, I64 -> Expr
build = |depth, v|
    if depth == 0 then
        if v == 0 then Var else Val(v)
    else
        Add(build(depth - 1, v + 1), build(depth - 1, Num.max(0, v - 1)))

append_add : Expr, Expr -> Expr
append_add = |left, right|
    when left is
        Add(a, b) -> Add(a, append_add(b, right))
        _ -> Add(left, right)

reassoc : Expr -> Expr
reassoc = |expr|
    when expr is
        Add(a, b) -> append_add(reassoc(a), reassoc(b))
        _ -> expr

fold : Expr -> Expr
fold = |expr|
    when expr is
        Add(a, b) ->
            when (fold(a), fold(b)) is
                (Val(x), Val(y)) -> Val(x + y)
                (Val(x), Add(Val(y), z)) | (Val(x), Add(z, Val(y))) -> Add(Val(x + y), z)
                (left, right) -> Add(left, right)

        _ -> expr

eval : Expr -> I64
eval = |expr|
    when expr is
        Var -> 0
        Val(n) -> n
        Add(a, b) -> eval(a) + eval(b)

leaves : Expr -> I64
leaves = |expr|
    when expr is
        Add(a, b) -> leaves(a) + leaves(b)
        _ -> 1

main! = |args|
    expr = build(argument(args, 0), 1)
    before = eval(expr)
    after = fold(reassoc(expr))
    if eval(after) != before then
        crash("folding changed the result")
    else
        Stdout.line!(Num.to_str(before * 1000003 + leaves(after)))
