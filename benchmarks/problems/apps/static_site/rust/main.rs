// Build a journal from dated Markdown posts, with a newest-first index.
use std::{env, fs, io, path::Path};

struct Post<'a> {
    date: &'a str,
    title: &'a str,
    lines: Vec<&'a str>,
}

fn parse(source: &str) -> io::Result<Post<'_>> {
    let mut lines = source.split('\n');
    let date = lines.next().unwrap_or_default();
    let title = lines
        .next()
        .and_then(|line| line.strip_prefix("# "))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Expected a post title"))?;
    Ok(Post {
        date,
        title,
        lines: lines.collect(),
    })
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('\'', "&#x27;")
        .replace('"', "&quot;")
}

fn block(line: &str) -> String {
    if line.is_empty() {
        String::new()
    } else if let Some(text) = line.strip_prefix("## ") {
        format!("<h2>{}</h2>\n", escape(text))
    } else if let Some(text) = line.strip_prefix("> ") {
        format!("<blockquote>{}</blockquote>\n", escape(text))
    } else {
        format!("<p>{}</p>\n", escape(line))
    }
}

fn page(title: &str, body: &str) -> String {
    format!("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><title>{title}</title></head>\n<body><h1>{title}</h1>\n{body}</body></html>\n")
}

fn write_page(dir: &Path, name: &str, html: &str) -> io::Result<i64> {
    fs::write(dir.join(name), html)?;
    Ok(html
        .bytes()
        .fold(0, |sum, b| (sum * 31 + i64::from(b)) % 1_000_000_007))
}

fn publish(dir: &Path, index: usize, post: &Post) -> io::Result<(String, i64)> {
    let name = format!("post-{}.html", index + 1);
    let title = escape(post.title);
    let date = format!("<time>{}</time>", escape(post.date));
    let content: String = post.lines.iter().map(|line| block(line)).collect();
    let html = page(
        &title,
        &format!("{date}\n{content}<a href=\"index.html\">Journal</a>\n"),
    );
    let link = format!("<li>{date} <a href=\"{name}\">{title}</a></li>\n");
    Ok((link, write_page(dir, &name, &html)?))
}

fn build(sources: &[String], dir: &Path) -> io::Result<i64> {
    let mut posts: Vec<_> = sources
        .iter()
        .map(|s| parse(s))
        .collect::<io::Result<_>>()?;
    posts.sort_by_key(|post| (post.date, post.title));
    posts.reverse();
    let entries = posts
        .iter()
        .enumerate()
        .map(|(i, post)| publish(dir, i, post))
        .collect::<io::Result<Vec<_>>>()?;
    let links: String = entries.iter().map(|(link, _)| link.as_str()).collect();
    let index = page("Journal", &format!("<ol>\n{links}</ol>\n"));
    let hash = write_page(dir, "index.html", &index)?;
    Ok(entries.iter().fold(hash, |sum, (_, hash)| sum + hash))
}

fn sample(i: i64) -> String {
    let day = (i * 17) % 28 + 1;
    let km = i % 11 + 1;
    format!(
        "2026-05-{day:02}\n# Field notes {i}: tides & trails\n\n\
        We followed the coast for {km} km from the café.\n\n\
        ## At the crossing\nThe tide was < 1 m and the path was clear.\n\
        > Leave the gate as you found it.\n"
    )
}

fn main() -> io::Result<()> {
    let mut args = env::args().skip(1);
    let input = args
        .next()
        .expect("usage: static_site COUNT or static_site INPUT_DIR OUTPUT_DIR");
    let hash = if let Some(output) = args.next() {
        let mut files = fs::read_dir(input)?
            .map(|e| e.map(|e| e.path()))
            .collect::<io::Result<Vec<_>>>()?;
        files.retain(|p| p.extension().is_some_and(|ext| ext == "md"));
        files.sort();
        let sources = files
            .into_iter()
            .map(fs::read_to_string)
            .collect::<io::Result<Vec<_>>>()?;
        build(&sources, Path::new(&output))?
    } else {
        let n: i64 = input
            .parse()
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "Expected post count"))?;
        let sources: Vec<_> = (1..=n).map(sample).collect();
        let dir = env::temp_dir().join(format!("static-site-{}", std::process::id()));
        fs::create_dir(&dir)?;
        let result = build(&sources, &dir);
        fs::remove_dir_all(dir)?;
        result?
    };
    println!("{hash}");
    Ok(())
}
