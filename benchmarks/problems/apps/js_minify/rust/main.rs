// Tokenize functions, fold integer products and rename parameters and constants.
use std::collections::BTreeMap;

fn lex(line: &str) -> Vec<&str> {
    let bytes = line.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        let start = i;
        match bytes[i] {
            b'/' if bytes.get(i + 1) == Some(&b'/') => break,
            b' ' | b'\t' | b',' | b'(' | b')' | b'{' | b';' => {
                i += 1;
                continue;
            }
            b'"' => {
                i += 1;
                while bytes[i] != b'"' {
                    if bytes[i] == b'\\' {
                        i += 1;
                    }
                    i += 1;
                }
                i += 1;
            }
            b'=' | b'*' | b'+' | b'}' => i += 1,
            _ => {
                while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
                    i += 1;
                }
                assert!(i > start, "unsupported token");
            }
        }
        tokens.push(&line[start..i]);
    }
    tokens
}

fn constant(tokens: &[&str]) -> Option<i64> {
    match tokens {
        [a, "*", b] => Some(a.parse::<i64>().ok()? * b.parse::<i64>().ok()?),
        _ => None,
    }
}

fn short(index: u8) -> String {
    assert!(index < 26);
    char::from(b'a' + index).to_string()
}

fn expression(names: &BTreeMap<&str, String>, tokens: &[&str]) -> String {
    tokens
        .iter()
        .map(|&token| names.get(token).map_or(token, String::as_str))
        .collect()
}

fn minify(source: &str) -> String {
    let mut names = BTreeMap::new();
    let mut next = 0;
    let mut output = String::new();
    for line in source.lines() {
        let tokens = lex(line);
        match tokens.as_slice() {
            [] => continue,
            ["function", name, args @ ..] => {
                names.clear();
                next = 0;
                for &arg in args {
                    names.insert(arg, short(next));
                    next += 1;
                }
                let params = args
                    .iter()
                    .map(|arg| names[arg].as_str())
                    .collect::<Vec<_>>()
                    .join(",");
                output.push_str(&format!("function {name}({params}){{"));
            }
            ["const", name, "=", expr @ ..] => {
                if let Some(value) = constant(expr) {
                    names.insert(*name, value.to_string());
                } else {
                    let value = expression(&names, expr);
                    let local = short(next);
                    next += 1;
                    output.push_str(&format!("const {local}={value};"));
                    names.insert(*name, local);
                }
            }
            ["return", expr @ ..] => {
                output.push_str(&format!("return {}", expression(&names, expr)))
            }
            ["}"] => output.push('}'),
            _ => panic!("unsupported statement"),
        }
    }
    output
}

fn main() {
    let output = minify(&std::env::args().nth(1).unwrap());
    let hash = output
        .bytes()
        .fold(0u64, |acc, b| (acc * 131 + u64::from(b)) % 1_000_000_007);
    println!("{} {hash}", output.len());
}
