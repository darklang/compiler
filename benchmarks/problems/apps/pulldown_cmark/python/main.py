"""Render release notes with headings, paragraphs, lists, and inline markup."""
import sys
import html
import re


def checksum(text):
    acc = 0
    for b in text.encode():
        acc = (acc * 131 + b) % 1_000_000_007
    return acc


def inline(text):
    text = html.escape(text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    return re.sub(r"\[(.+?)\]\((.+?)\)", r'<a href="\2">\1</a>', text)


def render(block):
    if block.startswith("## "):
        return f"<h2>{inline(block[3:])}</h2>\n"
    if block.startswith("- "):
        items = "".join(f"<li>{inline(line[2:])}</li>\n" for line in block.splitlines())
        return f"<ul>\n{items}</ul>\n"
    return f"<p>{inline(block)}</p>\n"


source = "\n\n".join(
    f"## Release {i}\n\nRead **changes** & [notes](/docs/{i}).\n\n- Fix `a < b`\n- Test **build** ✓"
    for i in range(1, int(sys.argv[1]) + 1)
)
print(checksum("".join(map(render, source.split("\n\n")))))
