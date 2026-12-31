// Find shortest paths across alternating walls using A* with a binary min-heap.
use std::cmp::Reverse;
use std::collections::{BinaryHeap, HashMap};
use std::hash::{BuildHasherDefault, DefaultHasher};

fn solve(n: i64, closed: bool) -> Option<i64> {
    let mut dist: HashMap<i64, i64, BuildHasherDefault<DefaultHasher>> = HashMap::default();
    let mut heap = BinaryHeap::new();
    let heuristic = |id: i64| 2 * (n - 1) - id % n - id / n;
    dist.insert(0, 0);
    heap.push(Reverse((heuristic(0), 0)));
    while let Some(Reverse((score, id))) = heap.pop() {
        let cost = score - heuristic(id);
        if id == n * n - 1 {
            return Some(cost);
        }
        if dist.get(&id) != Some(&cost) {
            continue;
        }
        let (x, y) = (id % n, id / n);
        for (u, v) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
            if u < 0 || u >= n || v < 0 || v >= n {
                continue;
            }
            let gap = if u % 10 == 2 { n - 1 } else { 0 };
            if u % 5 == 2 && u < n - 1 && (closed || v != gap) {
                continue;
            }
            let next = v * n + u;
            if dist.get(&next).is_some_and(|&old| old <= cost + 1) {
                continue;
            }
            dist.insert(next, cost + 1);
            heap.push(Reverse((cost + 1 + heuristic(next), next)));
        }
    }
    None
}

fn main() {
    let n = std::env::args().nth(1).unwrap().parse().unwrap();
    let distance =
        |closed| solve(n, closed).map_or_else(|| "unreachable".to_owned(), |d| d.to_string());
    println!("{} {}", distance(false), distance(true));
}
