#!/usr/bin/env python3
"""Compare compiled Dark and Rust sites, including the files behind the checksums."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile


def render(binary, sources, output):
    output.mkdir()
    stdout = subprocess.check_output([binary, sources, output])
    pages = {file.name: file.read_bytes() for file in output.iterdir()}
    total = 0
    for page in pages.values():
        checksum = 0
        for byte in page:
            checksum = (31 * checksum + byte) % 1_000_000_007
        total += checksum
    if stdout != f"{total}\n".encode():
        raise ValueError(f"{binary} checksum disagrees with files on disk")
    return pages


def check(dark, rust):
    profiles = Path(__file__).resolve().parents[3] / "profiles.json"
    for workload in json.loads(profiles.read_text())["workloads"]["static_site"].values():
        for binary in (dark, rust):
            if subprocess.check_output([binary, *workload["args"]]) != workload["expected_stdout"].encode():
                raise ValueError(f"{binary} failed for {workload['args']}")

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        sources = root / "posts"
        sources.mkdir()
        (sources / "ignored.txt").write_text("Not a post")
        for size in (0, 3):
            if size:
                (sources / "a.md").write_text("2026-03-01\n# Old\nFirst post\n")
                (sources / "b.md").write_text("2026-05-01\n# Beach\n## Dunes\n")
                (sources / "c.md").write_text("2026-05-01\n# Tides & <rocks>\n\n## Café\n> x < y\nA & B\nHe said \"it's safe\"\n")
            pages = render(dark, sources, root / f"dark-{size}")
            if pages != render(rust, sources, root / f"rust-{size}"):
                raise ValueError("Dark and Rust generated different sites")
            if set(pages) != {"index.html", *(f"post-{i+1}.html" for i in range(size))}:
                raise ValueError("Unexpected output files")
        index = pages["index.html"].decode()
        links = ['href="post-1.html">Tides &amp; &lt;rocks&gt;', 'href="post-2.html">Beach', 'href="post-3.html">Old']
        if not index.index(links[0]) < index.index(links[1]) < index.index(links[2]):
            raise ValueError("Posts are out of order")
        article = pages["post-1.html"].decode()
        for fragment in ("<h2>Café</h2>", "<blockquote>x &lt; y</blockquote>", "<p>A &amp; B</p>",
                         "<p>He said &quot;it&#x27;s safe&quot;</p>", 'href="index.html"'):
            if fragment not in article:
                raise ValueError(f"Missing HTML: {fragment}")

        (sources / "bad.md").write_text("2026-03-01\nMissing title marker\n")
        for binary in (dark, rust):
            dest = root / Path(binary).name
            dest.mkdir(exist_ok=True)
            result = subprocess.run([binary, sources, dest], capture_output=True)
            if result.returncode != 1 or b"Expected a post title" not in result.stdout + result.stderr or any(dest.iterdir()):
                raise ValueError(f"{binary} failed to reject malformed input before publishing")


if __name__ == "__main__":
    check(*sys.argv[1:])
