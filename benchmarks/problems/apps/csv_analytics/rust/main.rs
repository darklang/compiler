// Join service targets and pivot request outcomes by borough and agency.
use std::collections::HashMap;
use std::convert::TryInto;
use std::hash::{BuildHasherDefault, DefaultHasher};
type Table<V> = HashMap<String, V, BuildHasherDefault<DefaultHasher>>;

#[derive(Default)]
struct Totals {
    pending: i64,
    on_time: i64,
    late: i64,
    hours: i64,
}

// One record per line, with doubled quotes inside quoted fields.
fn row(line: &str) -> Vec<String> {
    let mut fields = Vec::new();
    let mut value = String::new();
    let mut quoted = false;
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                chars.next();
                value.push('"');
            }
            '"' => quoted = !quoted,
            ',' if !quoted => fields.push(std::mem::take(&mut value)),
            _ => value.push(c),
        }
    }
    assert!(!quoted);
    fields.push(value);
    fields
}

fn main() {
    let input = std::env::args().nth(1).unwrap();
    let (lookup, requests) = input.split_once("\n\n").unwrap();
    let mut services = Table::default();
    for line in lookup.lines() {
        let [kind, agency, target]: [String; 3] = row(line).try_into().unwrap();
        services.insert(kind, (agency, target.parse::<i64>().unwrap()));
    }
    let mut groups = Table::<Totals>::default();
    for line in requests.lines() {
        let [_, borough, kind, elapsed]: [String; 4] = row(line).try_into().unwrap();
        if let Some((agency, target)) = services.get(&kind) {
            let totals = groups.entry(format!("{borough}/{agency}")).or_default();
            if elapsed.is_empty() {
                totals.pending += 1;
            } else {
                let hours: i64 = elapsed.parse().unwrap();
                if hours <= *target {
                    totals.on_time += 1;
                } else {
                    totals.late += 1;
                }
                totals.hours += hours;
            }
        }
    }
    let mut keys = groups.keys().collect::<Vec<_>>();
    keys.sort();
    let rows = keys
        .into_iter()
        .map(|key| {
            let t = &groups[key];
            format!("{key},{},{},{},{}", t.pending, t.on_time, t.late, t.hours)
        })
        .collect::<Vec<_>>();
    println!("{}", rows.join(";"));
}
