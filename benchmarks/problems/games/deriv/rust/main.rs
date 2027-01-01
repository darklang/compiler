// Differentiate x^x repeatedly with Roc's constant gathering and reassociation rules.
use std::rc::Rc;
use Expr::*;

type Term = Rc<Expr>;

enum Expr {
    Num(i64),
    X,
    Add(Term, Term),
    Mul(Term, Term),
    Pow(Term, Term),
    Ln(Term),
}

fn num(n: i64) -> Term {
    Rc::new(Num(n))
}

fn add(a: Term, b: Term) -> Term {
    match (&*a, &*b) {
        (Num(n), Num(m)) => num(n + m),
        (Num(0), _) => b,
        (_, Num(0)) => a,
        (_, Num(_)) => add(b, a),
        (_, Add(x, g)) if matches!(**x, Num(_)) => {
            if let (Num(n), Num(m)) = (&*a, &**x) {
                add(num(n + m), g.clone())
            } else {
                add(x.clone(), add(a, g.clone()))
            }
        }
        (Add(f, g), _) => add(f.clone(), add(g.clone(), b)),
        _ => Rc::new(Add(a, b)),
    }
}

fn mul(a: Term, b: Term) -> Term {
    match (&*a, &*b) {
        (Num(n), Num(m)) => num(n * m),
        (Num(0), _) | (_, Num(0)) => num(0),
        (Num(1), _) => b,
        (_, Num(1)) => a,
        (_, Num(_)) => mul(b, a),
        (_, Mul(x, g)) if matches!(**x, Num(_)) => {
            if let (Num(n), Num(m)) = (&*a, &**x) {
                mul(num(n * m), g.clone())
            } else {
                mul(x.clone(), mul(a, g.clone()))
            }
        }
        (Mul(f, g), _) => mul(f.clone(), mul(g.clone(), b)),
        _ => Rc::new(Mul(a, b)),
    }
}

fn inverse(f: &Term) -> Term {
    Rc::new(Pow(f.clone(), num(-1)))
}

fn derivative(expr: &Term) -> Term {
    match &**expr {
        Num(_) => num(0),
        X => num(1),
        Add(f, g) => add(derivative(f), derivative(g)),
        Mul(f, g) => add(mul(f.clone(), derivative(g)), mul(g.clone(), derivative(f))),
        Pow(f, g) => mul(
            expr.clone(),
            add(
                mul(mul(g.clone(), derivative(f)), inverse(f)),
                mul(Rc::new(Ln(f.clone())), derivative(g)),
            ),
        ),
        Ln(f) => mul(derivative(f), inverse(f)),
    }
}

fn count(expr: &Expr) -> usize {
    match expr {
        Add(a, b) | Mul(a, b) | Pow(a, b) => count(a) + count(b),
        Ln(a) => count(a),
        _ => 1,
    }
}

fn main() {
    let n = std::env::args().nth(1).unwrap().parse::<usize>().unwrap();
    let mut expr = Rc::new(Pow(Rc::new(X), Rc::new(X)));
    for _ in 0..n {
        expr = derivative(&expr);
    }
    println!("{}", count(&expr));
}
