// Reassociate and fold Roc c_fold's generated addition trees, retaining variable leaves.
use std::rc::Rc;
use Expr::*;

enum Expr {
    Num(i64),
    Var,
    Add(Rc<Expr>, Rc<Expr>),
}

fn build(depth: usize, v: i64) -> Rc<Expr> {
    Rc::new(if depth == 0 {
        if v == 0 {
            Var
        } else {
            Num(v)
        }
    } else {
        Add(build(depth - 1, v + 1), build(depth - 1, (v - 1).max(0)))
    })
}

fn append(left: Rc<Expr>, right: Rc<Expr>) -> Rc<Expr> {
    match left.as_ref() {
        Add(a, b) => Rc::new(Add(a.clone(), append(b.clone(), right))),
        _ => Rc::new(Add(left, right)),
    }
}

fn reassociate(e: &Rc<Expr>) -> Rc<Expr> {
    match e.as_ref() {
        Add(a, b) => append(reassociate(a), reassociate(b)),
        _ => e.clone(),
    }
}

fn fold(e: &Rc<Expr>) -> Rc<Expr> {
    let Add(a, b) = e.as_ref() else {
        return e.clone();
    };
    let (l, r) = (fold(a), fold(b));
    if let Num(n) = l.as_ref() {
        match r.as_ref() {
            Num(m) => return Rc::new(Num(n + m)),
            Add(x, y) => match (x.as_ref(), y.as_ref()) {
                (Num(m), _) => return Rc::new(Add(Rc::new(Num(n + m)), y.clone())),
                (_, Num(m)) => return Rc::new(Add(Rc::new(Num(n + m)), x.clone())),
                _ => (),
            },
            _ => (),
        }
    }
    Rc::new(Add(l, r))
}

fn eval(e: &Expr) -> i64 {
    match e {
        Num(n) => *n,
        Var => 0,
        Add(x, y) => eval(x) + eval(y),
    }
}

fn leaves(e: &Expr) -> i64 {
    match e {
        Add(x, y) => leaves(x) + leaves(y),
        _ => 1,
    }
}

fn main() {
    let mut args = std::env::args()
        .skip(1)
        .map(|s| s.parse::<usize>().unwrap());
    let depth = args.next().unwrap();
    let mut acc = 0;
    for _ in 0..args.next().unwrap() {
        let expr = build(depth, 1);
        let before = eval(&expr);
        let after = fold(&reassociate(&expr));
        assert_eq!(eval(&after), before);
        acc += before * 1000003 + leaves(&after);
    }
    println!("{acc}");
}
