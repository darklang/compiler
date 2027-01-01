// Parse flat component styles, compact values and combine adjacent identical rules.
#[derive(PartialEq)]
struct Declaration {
    property: String,
    value: String,
}
struct Rule {
    selectors: Vec<String>,
    declarations: Vec<Declaration>,
}

fn parts(text: &str, sep: char) -> impl Iterator<Item = &str> {
    text.split(sep).map(str::trim).filter(|s| !s.is_empty())
}

fn parse(block: &str) -> Rule {
    let source = block.split_once("*/").map_or(block, |(_, rest)| rest);
    let (head, body) = source.split_once('{').unwrap();
    let selectors = parts(head, ',').map(str::to_owned).collect();
    let declarations = parts(body, ';')
        .map(|s| {
            let (p, v) = s.split_once(':').unwrap();
            Declaration {
                property: p.trim().to_owned(),
                value: v.trim().to_owned(),
            }
        })
        .collect();
    Rule {
        selectors,
        declarations,
    }
}

fn compact(decl: &mut Declaration) {
    match decl.property.as_str() {
        "color" | "background-color" => {
            decl.value.make_ascii_lowercase();
            if let [b'#', r, r2, g, g2, b, b2] = decl.value.as_bytes() {
                if r == r2 && g == g2 && b == b2 {
                    decl.value = String::from_utf8(vec![b'#', *r, *g, *b]).unwrap();
                }
            }
        }
        "margin" | "padding" => {
            let mut sides = parts(&decl.value, ' ')
                .map(|s| if s == "0px" { "0" } else { s })
                .collect::<Vec<_>>();
            if sides.len() == 4 && sides[1] == sides[3] {
                sides.pop();
                if sides[0] == sides[2] {
                    sides.pop();
                    if sides[0] == sides[1] {
                        sides.pop();
                    }
                }
            }
            decl.value = sides.join(" ");
        }
        _ => {}
    }
}

fn render(rule: Rule) -> String {
    let body = rule
        .declarations
        .into_iter()
        .map(|d| d.property + ":" + &d.value)
        .collect::<Vec<_>>()
        .join(";");
    format!("{}{{{body}}}", rule.selectors.join(","))
}

fn main() {
    let source = std::env::args().nth(1).unwrap();
    let parsed = parts(&source, '}').map(parse).collect::<Vec<_>>();
    let mut rules = Vec::<Rule>::new();
    for mut rule in parsed {
        for s in &mut rule.selectors {
            *s = s.replace(" > ", ">");
        }
        rule.declarations.iter_mut().for_each(compact);
        match rules.last_mut() {
            Some(prev) if prev.declarations == rule.declarations => {
                prev.selectors.extend(rule.selectors)
            }
            _ => rules.push(rule),
        }
    }
    let count = rules.len();
    let output = rules.into_iter().map(render).collect::<String>();
    let checksum = output
        .bytes()
        .fold(0i64, |acc, b| (acc * 131 + i64::from(b)) % 1_000_000_007);
    println!("{count} {checksum}");
}
