"""Render a complete inline revision with small-equality cleanup."""
import sys
from difflib import SequenceMatcher


def checksum(text):
    acc = 0
    for b in text.encode():
        acc = (acc * 131 + b) % 1_000_000_007
    return acc


n = int(sys.argv[1])
before = "Status X.Y\nRemove !!!\nAppend here\n" * n
after = "Status A.B\nRemove \nAppend here+++\n" * n
edits = []
for op in SequenceMatcher(None, before, after, autojunk=False).get_opcodes():
    tag, i, j, x, y = op
    while tag != "equal" and len(edits) >= 2 and edits[-1][0] == "equal":
        _, a, b, u, v = edits[-2]
        size = i - b
        if size > max(b - a, v - u) or size > max(j - i, y - x):
            break
        del edits[-2:]
        tag, i, x = "replace", a, u
    edits.append((tag, i, j, x, y))

chunks = []
for tag, i, j, x, y in edits:
    if tag == "equal":
        chunks.append(before[i:j])
    if tag in ("delete", "replace"):
        chunks.append(f"<del>{before[i:j]}</del>")
    if tag in ("insert", "replace"):
        chunks.append(f"<ins>{after[x:y]}</ins>")
print(checksum("".join(chunks)))
