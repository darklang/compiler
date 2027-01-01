// Render a complete inline revision using bidirectional Myers search on ASCII documents.
use dissimilar::{diff, Chunk};

fn checksum(text: &str) -> i64 {
    text.bytes()
        .fold(0, |acc, b| (acc * 131 + i64::from(b)) % 1_000_000_007)
}

fn main() {
    let n = std::env::args().nth(1).unwrap().parse::<usize>().unwrap();
    let before = "Status X.Y\nRemove !!!\nAppend here\n".repeat(n);
    let after = "Status A.B\nRemove \nAppend here+++\n".repeat(n);
    let mut output = String::new();
    for chunk in diff(&before, &after) {
        match chunk {
            Chunk::Equal(s) => output.push_str(s),
            Chunk::Delete(s) => output.push_str(&format!("<del>{s}</del>")),
            Chunk::Insert(s) => output.push_str(&format!("<ins>{s}</ins>")),
        }
    }
    println!("{}", checksum(&output));
}
