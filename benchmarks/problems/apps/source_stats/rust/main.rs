// Count code, comment and blank lines by language across a packed source tree.
use std::collections::BTreeMap;

#[derive(Default)]
struct Counts {
    files: usize,
    code: usize,
    comments: usize,
    blanks: usize,
}

fn count_line(line: &str, python: bool, block: &mut bool, counts: &mut Counts) {
    let mut chars = line.chars().peekable();
    let mut quote = None;
    let mut code = false;
    let mut comment = *block;
    while let Some(c) = chars.next() {
        if *block {
            if c == '*' && chars.next_if_eq(&'/').is_some() {
                *block = false;
            }
        } else if let Some(q) = quote {
            if c == '\\' {
                chars.next();
            } else if c == q {
                quote = None;
            }
        } else if (python && c == '#') || (!python && c == '/' && chars.peek() == Some(&'/')) {
            comment = true;
            break;
        } else if !python && c == '/' && chars.next_if_eq(&'*').is_some() {
            comment = true;
            *block = true;
        } else if !matches!(c, ' ' | '\t') {
            code = true;
            if matches!(c, '"' | '\'') {
                quote = Some(c);
            }
        }
    }
    if code {
        counts.code += 1;
    } else if comment {
        counts.comments += 1;
    } else {
        counts.blanks += 1;
    }
}

fn main() {
    let input = std::env::args().nth(1).unwrap();
    let mut groups = BTreeMap::<_, Counts>::new();
    for file in input.split("\n@@\n") {
        let mut lines = file.split('\n');
        let lang = match lines.next().unwrap().rsplit('.').next().unwrap() {
            "rs" => "Rust",
            "js" => "JavaScript",
            "py" => "Python",
            _ => panic!("unknown extension"),
        };
        let counts = groups.entry(lang).or_default();
        counts.files += 1;
        let mut block = false;
        for line in lines {
            count_line(line, lang == "Python", &mut block, counts);
        }
    }
    let rows = groups
        .into_iter()
        .map(|(name, c)| format!("{name},{},{},{},{}", c.files, c.code, c.comments, c.blanks))
        .collect::<Vec<_>>();
    println!("{}", rows.join(";"));
}
