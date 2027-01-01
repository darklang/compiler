// Rasterize a flat SVG scene in paint order, sampling each pixel at its center.
use std::collections::BTreeMap;

enum Geometry {
    Rect(i64, i64),
    Circle(i64, i64, i64),
}

struct Shape {
    top: i64,
    bottom: i64,
    geometry: Geometry,
    color: i64,
}

fn tag(line: &str) -> (&str, BTreeMap<&str, &str>) {
    let mut parts = line.split(' ');
    let name = parts.next().unwrap();
    let attrs = parts
        .map(|s| {
            let (key, rest) = s.split_once("=\"").unwrap();
            (key, rest.split_once('"').unwrap().0)
        })
        .collect();
    (name, attrs)
}

fn parse(line: &str) -> Shape {
    let (name, attrs) = tag(line);
    let num = |key: &str| attrs[key].parse::<i64>().unwrap();
    let color = (1 << 24) + i64::from_str_radix(&attrs["fill"][1..], 16).unwrap();
    match name {
        "<rect" => {
            let (x, y) = (num("x"), num("y"));
            Shape {
                top: y,
                bottom: y + num("height"),
                geometry: Geometry::Rect(x, x + num("width")),
                color,
            }
        }
        "<circle" => {
            let (x, y, r) = (num("cx"), num("cy"), num("r"));
            Shape {
                top: y - r,
                bottom: y + r,
                geometry: Geometry::Circle(x, y, r),
                color,
            }
        }
        _ => panic!("unsupported element"),
    }
}

fn covers(shape: &Shape, x: i64, y: i64) -> bool {
    match shape.geometry {
        Geometry::Rect(left, right) => left <= x && x < right,
        Geometry::Circle(cx, cy, r) => {
            let dx = 2 * (x - cx) + 1;
            let dy = 2 * (y - cy) + 1;
            dx * dx + dy * dy <= 4 * r * r
        }
    }
}

fn main() {
    let source = std::env::args().nth(1).unwrap();
    let mut lines = source.lines();
    let (_, attrs) = tag(lines.next().unwrap());
    assert_eq!(lines.next_back(), Some("</svg>"));
    let width = attrs["width"].parse::<i64>().unwrap();
    let height = attrs["height"].parse::<i64>().unwrap();
    let shapes = lines.rev().map(parse).collect::<Vec<_>>();
    let mut count = 0;
    let mut hash = 0;
    for y in 0..height {
        let active = shapes
            .iter()
            .filter(|s| s.top <= y && y < s.bottom)
            .collect::<Vec<_>>();
        for x in 0..width {
            let color = active
                .iter()
                .find(|s| covers(s, x, y))
                .map_or(0, |s| s.color);
            if color != 0 {
                count += 1;
            }
            hash = (hash * 131 + color) % 1_000_000_007;
        }
    }
    println!("{count} {hash}");
}
