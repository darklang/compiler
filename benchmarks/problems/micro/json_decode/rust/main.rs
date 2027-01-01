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
    let n = std::env::args().nth(1).unwrap().parse::<usize>().unwrap();
    let pair = r#"{"x":2.0,"y":0.5,"z":0.25},{"z":-0.5,"x":1.25,"y":3.0}"#;
    let input = format!(r#"{{"coordinates":[{}]}}"#, vec![pair; n].join(","));
    let doc: Document = serde_json::from_str(&input).unwrap();
    let total = doc
        .coordinates
        .iter()
        .fold(0., |acc, p| acc + p.x + 2. * p.y + 4. * p.z);
    println!("{}", (total * 4.) as i64);
}
