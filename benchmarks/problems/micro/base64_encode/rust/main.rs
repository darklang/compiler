// Check padded Base64 encode against a precomputed vector on every iteration.
use base64::{engine::general_purpose::STANDARD, Engine};

fn main() {
    let mut args = std::env::args()
        .skip(1)
        .map(|s| s.parse::<usize>().unwrap());
    let blocks = args.next().unwrap();
    let raw = ("Dark!#$%1234".repeat(blocks) + "x").into_bytes();
    let encoded = "RGFyayEjJCUxMjM0".repeat(blocks) + "eA==";
    let mut total = 0;
    for _ in 0..args.next().unwrap() {
        let actual = STANDARD.encode(&raw);
        assert_eq!(actual, encoded);
        total += raw.len();
    }
    println!("{total}");
}
