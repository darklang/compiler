// Count words and query exact frequencies in a low-nibble-first 16-way trie.

#[derive(Default)]
struct Trie {
    count: u64,
    children: [Option<Box<Trie>>; 16],
}

fn slots(word: &str) -> impl Iterator<Item = usize> + '_ {
    word.bytes()
        .flat_map(|b| [usize::from(b % 16), usize::from(b / 16)])
}

impl Trie {
    fn insert(&mut self, word: &str) {
        let mut current = self;
        for slot in slots(word) {
            current = current.children[slot].get_or_insert_with(Box::default);
        }
        current.count += 1;
    }

    fn frequency(&self, word: &str) -> u64 {
        let mut current = self;
        for slot in slots(word) {
            let Some(child) = current.children[slot].as_ref() else {
                return 0;
            };
            current = child;
        }
        current.count
    }
}

fn main() {
    let mut args = std::env::args()
        .skip(1)
        .map(|s| s.parse::<usize>().unwrap());
    let (n, vocabulary) = (args.next().unwrap(), args.next().unwrap());
    let mut trie = Trie::default();
    for i in (1..=n).rev() {
        trie.insert(&format!("word{}", (i * 31) % vocabulary));
    }
    let mut acc = 1;
    for i in (0..=vocabulary).rev() {
        acc = (acc * 131 + trie.frequency(&format!("word{i}"))) % 1000000007;
    }
    println!("{acc}");
}
