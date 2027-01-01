"""Publish a generated journal in the runner's private working directory."""
from html import escape
from pathlib import Path
import sys


def sample(i):
    return (
        f"2026-05-{i * 17 % 28 + 1:02}\n# Field notes {i}: tides & trails\n\n"
        f"We followed the coast for {i % 11 + 1} km from the café.\n\n"
        "## At the crossing\nThe tide was < 1 m and the path was clear.\n"
        "> Leave the gate as you found it.\n"
    )


def parse(source):
    date, heading, *body = source.splitlines()
    return date, heading.removeprefix("# "), body


def block(line):
    if line.startswith("## "):
        return f"<h2>{escape(line[3:])}</h2>\n"
    if line.startswith("> "):
        return f"<blockquote>{escape(line[2:])}</blockquote>\n"
    return f"<p>{escape(line)}</p>\n" if line else ""


def publish(name, title, body):
    data = (
        '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
        f"<title>{title}</title></head>\n<body><h1>{title}</h1>\n{body}</body></html>\n"
    ).encode()
    with Path(name).open("xb") as page:
        page.write(data)
    checksum = 0
    for byte in data:
        checksum = (checksum * 31 + byte) % 1000000007
    return checksum


posts = [parse(sample(i)) for i in range(1, int(sys.argv[1]) + 1)]
links = []
total = 0
for i, (date, title, lines) in enumerate(sorted(posts, reverse=True), 1):
    name = f"post-{i}.html"
    title = escape(title)
    stamp = f"<time>{escape(date)}</time>"
    content = "".join(map(block, lines))
    total += publish(name, title, f'{stamp}\n{content}<a href="index.html">Journal</a>\n')
    links.append(f'<li>{stamp} <a href="{name}">{title}</a></li>\n')
print(total + publish("index.html", "Journal", "<ol>\n" + "".join(links) + "</ol>\n"))
