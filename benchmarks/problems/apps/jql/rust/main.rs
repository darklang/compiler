// Query nested repository records and serialize the projected columns.

fn checksum(text: &str) -> i64 {
    text.bytes()
        .fold(0, |acc, b| (acc * 131 + i64::from(b)) % 1_000_000_007)
}

fn main() {
    let mut args = std::env::args().skip(1);
    let n = args.next().unwrap().parse::<usize>().unwrap();
    let query = args.next().unwrap();
    let rows = (0..n)
        .map(|i| format!(r#"{{"id":{i},"name":"repo-{i}","owner":{{"login":"user-{i}"}}}}"#))
        .collect::<Vec<_>>();
    let input = format!(r#"{{"items":[{}]}}"#, rows.join(","));
    let doc = serde_json::from_str(&input).unwrap();
    // Both profiles use fewer than eight groups, so the runner stays serial.
    let result = jql_runner::runner::raw(&query, &doc).unwrap();
    println!("{}", checksum(&serde_json::to_string(&result).unwrap()));
}
