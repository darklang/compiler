// Decode a typed coordinate array with alternating field order and sum all three axes.
use serde::Deserialize;

#[derive(Deserialize)]
struct Point {
    x: f64,
    y: f64,
    z: f64,
}

#[derive(Deserialize)]
struct Document {
    coordinates: Vec<Point>,
}

fn main() {
    let mut args = std::env::args()
        .skip(1)
        .map(|s| s.parse::<usize>().unwrap());
    let pair = r#"{"x":2.0,"y":0.5,"z":0.25},{"z":-0.5,"x":1.25,"y":3.0}"#;
    let input = format!(
        r#"{{"coordinates":[{}]}}"#,
        vec![pair; args.next().unwrap()].join(",")
    );
    let mut sum = 0;
    for _ in 0..args.next().unwrap() {
        let doc: Document = serde_json::from_str(&input).unwrap();
        let total = doc
            .coordinates
            .iter()
            .fold(0., |acc, p| acc + p.x + 2. * p.y + 4. * p.z);
        sum += (total * 4.) as i64;
    }
    println!("{sum}");
}
