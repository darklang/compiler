// Exercise constant-time LRU promotion and eviction with two deterministic key streams.
use std::collections::HashMap;
use std::hash::{BuildHasherDefault, DefaultHasher};

struct Cache {
    first: Option<i64>,
    last: Option<i64>,
    entries: HashMap<i64, (Option<i64>, Option<i64>), BuildHasherDefault<DefaultHasher>>,
}

impl Cache {
    fn unlink(&mut self, key: i64) {
        let (older, newer) = self.entries.remove(&key).unwrap();
        match older {
            Some(k) => self.entries.get_mut(&k).unwrap().1 = newer,
            None => self.first = newer,
        }
        match newer {
            Some(k) => self.entries.get_mut(&k).unwrap().0 = older,
            None => self.last = older,
        }
    }

    fn push(&mut self, key: i64) {
        match self.last {
            Some(k) => self.entries.get_mut(&k).unwrap().1 = Some(key),
            None => self.first = Some(key),
        }
        self.entries.insert(key, (self.last, None));
        self.last = Some(key);
    }
}

fn next(seed: i64) -> i64 {
    (seed * 1103515245 + 12345) % 2147483648
}

fn main() {
    let mut args = std::env::args().skip(1).map(|s| s.parse::<i64>().unwrap());
    let capacity = args.next().unwrap();
    let requests = args.next().unwrap();
    let mut cache = Cache {
        first: None,
        last: None,
        entries: HashMap::default(),
    };
    let (mut a, mut b, mut hits) = (0, 1, 0);
    for _ in 0..requests {
        a = next(a);
        b = next(b);
        let x = a % (capacity * 10);
        let y = b % (capacity * 10);
        if cache.entries.contains_key(&x) {
            cache.unlink(x)
        } else if cache.entries.len() == capacity as usize {
            cache.unlink(cache.first.unwrap())
        }
        cache.push(x);
        if cache.entries.contains_key(&y) {
            cache.unlink(y);
            cache.push(y);
            hits += 1
        }
    }
    println!("{hits} {}", requests - hits);
}
