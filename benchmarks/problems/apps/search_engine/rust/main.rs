// Build an inverted index and merge sorted posting lists for Boolean queries.
use std::collections::HashMap;
use std::hash::{BuildHasherDefault, DefaultHasher};

#[derive(Clone, Copy)]
struct Hit {
    doc: usize,
    score: i64,
}
type Index = HashMap<String, Vec<Hit>, BuildHasherDefault<DefaultHasher>>;

fn build_index(source: &str) -> Index {
    let mut index = Index::default();
    for (doc, row) in source.lines().enumerate() {
        let (title, body) = row.split_once('\t').unwrap();
        for (field, weight) in [(title, 3), (body, 1)] {
            for term in field.to_ascii_lowercase().split_ascii_whitespace() {
                let hits = index.entry(term.to_owned()).or_default();
                match hits.last_mut() {
                    Some(hit) if hit.doc == doc => hit.score += weight,
                    _ => hits.push(Hit { doc, score: weight }),
                }
            }
        }
    }
    index
}

#[derive(PartialEq)]
enum Op {
    Union,
    Intersect,
    Exclude,
}

fn merge(mut left: &[Hit], mut right: &[Hit], op: Op) -> Vec<Hit> {
    let mut hits = Vec::new();
    while let ([a, xs @ ..], [b, ys @ ..]) = (left, right) {
        if a.doc == b.doc {
            if op != Op::Exclude {
                hits.push(Hit {
                    doc: a.doc,
                    score: a.score + b.score,
                });
            }
            left = xs;
            right = ys;
        } else if a.doc < b.doc {
            if op != Op::Intersect {
                hits.push(*a);
            }
            left = xs;
        } else {
            if op == Op::Union {
                hits.push(*b);
            }
            right = ys;
        }
    }
    if op != Op::Intersect {
        hits.extend_from_slice(left);
    }
    if op == Op::Union {
        hits.extend_from_slice(right);
    }
    hits
}

fn search(index: &Index, query: &str) -> String {
    let postings = |term: &str| index.get(term).map_or(&[][..], Vec::as_slice);
    let weighted = |term: &str| {
        let hits = postings(term);
        let weight = 10000 / (1 + hits.len() as i64);
        hits.iter()
            .map(|h| Hit {
                doc: h.doc,
                score: h.score * weight,
            })
            .collect::<Vec<_>>()
    };
    let mut matches = Vec::new();
    for clause in query.to_ascii_lowercase().split('|') {
        let mut terms = clause.split_ascii_whitespace();
        let mut group = weighted(terms.next().unwrap());
        for term in terms {
            group = match term.strip_prefix('-') {
                Some(excluded) => merge(&group, postings(excluded), Op::Exclude),
                None => merge(&group, &weighted(term), Op::Intersect),
            };
        }
        matches = merge(&matches, &group, Op::Union);
    }
    matches.sort_by_key(|h| (-h.score, h.doc));
    let best = matches
        .iter()
        .take(5)
        .map(|h| format!("{}:{}", h.doc, h.score))
        .collect::<Vec<_>>()
        .join(",");
    format!("{}[{best}]", matches.len())
}

fn main() {
    let mut args = std::env::args().skip(1);
    let index = build_index(&args.next().unwrap());
    let queries = args.next().unwrap();
    println!(
        "{}",
        queries
            .split(';')
            .map(|q| search(&index, q))
            .collect::<Vec<_>>()
            .join(";")
    );
}
