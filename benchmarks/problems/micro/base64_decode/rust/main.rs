// Check one padded Base64 decode against a precomputed vector.
use base64::{engine::general_purpose::STANDARD, Engine};

fn main() {
    let n = std::env::args().nth(1).unwrap().parse::<usize>().unwrap();
    let raw = ("Dark!#$%1234".repeat(n) + "x").into_bytes();
    let encoded = "RGFyayEjJCUxMjM0".repeat(n) + "eA==";
    let actual = STANDARD.decode(&encoded).unwrap();
    assert_eq!(actual, raw);
    println!("{}", raw.len());
}
