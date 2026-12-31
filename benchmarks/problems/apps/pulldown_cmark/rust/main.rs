// Render release notes with headings, paragraphs, lists, and inline markup.
use pulldown_cmark::{html, Parser};

fn checksum(text: &str) -> i64 {
    text.bytes()
        .fold(0, |acc, b| (acc * 131 + i64::from(b)) % 1_000_000_007)
}

fn main() {
    let n = std::env::args().nth(1).unwrap().parse::<usize>().unwrap();
    let markdown = (1..=n)
        .map(|i| {
            format!(
                "## Release {i}\n\nRead **changes** & [notes](/docs/{i}).\n\n\
                 - Fix `a < b`\n- Test **build** ✓"
            )
        })
        .collect::<Vec<_>>()
        .join("\n\n");
    let mut html = String::new();
    html::push_html(&mut html, Parser::new(&markdown));
    println!("{}", checksum(&html));
}
