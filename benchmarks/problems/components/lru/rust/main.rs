// Exercise constant-time LRU promotion and eviction with two deterministic key streams.
use std::collections::HashMap;
use std::hash::{BuildHasherDefault, DefaultHasher};

struct Cache {
    first: i64,
    last: i64,
    entries: HashMap<i64, (i64, i64), BuildHasherDefault<DefaultHasher>>,
}

impl Cache {
    fn unlink(&mut self, key: i64) {
        let (older, newer) = self.entries.remove(&key).unwrap();
        if older < 0 {
            self.first = newer
        } else {
            self.entries.get_mut(&older).unwrap().1 = newer
        }
        if newer < 0 {
            self.last = older
        } else {
            self.entries.get_mut(&newer).unwrap().0 = older
        }
    }

    fn push(&mut self, key: i64) {
        if self.last < 0 {
            self.first = key
        } else {
            self.entries.get_mut(&self.last).unwrap().1 = key
        }
        self.entries.insert(key, (self.last, -1));
        self.last = key;
    }
}

fn next(seed: i64) -> i64 {
    (seed * 1103515245 + 12345) % 2147483648
}

fn main() {
    let mut args = std::env::args().skip(1).map(|s| s.parse::<i64>().unwrap());
    let capacity = args.next().unwrap();
    let runs = args.next().unwrap();
    let mut cache = Cache {
        first: -1,
        last: -1,
        entries: HashMap::default(),
    };
    let (mut a, mut b, mut hits) = (0, 1, 0);
    for _ in 0..runs {
        a = next(a);
        b = next(b);
        let x = a % (capacity * 10);
        let y = b % (capacity * 10);
        if cache.entries.contains_key(&x) {
            cache.unlink(x)
        } else if cache.entries.len() == capacity as usize {
            cache.unlink(cache.first)
        }
        cache.push(x);
        if cache.entries.contains_key(&y) {
            cache.unlink(y);
            cache.push(y);
            hits += 1
        }
    }
    println!("{hits} {}", runs - hits);
}
