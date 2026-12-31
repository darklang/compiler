"""Render a complete inline revision using bidirectional Myers search on ASCII documents."""
import sys
from difflib import SequenceMatcher


def checksum(text):
    acc = 0
    for b in text.encode():
        acc = (acc * 131 + b) % 1_000_000_007
    return acc


n = int(sys.argv[1])
before = "Status X\nRemove !!!\nAppend here\n" * n
after = "Status Y\nRemove \nAppend here+++\n" * n
chunks = []
for tag, i, j, x, y in SequenceMatcher(None, before, after, autojunk=False).get_opcodes():
    if tag == "equal":
        chunks.append(before[i:j])
    if tag in ("delete", "replace"):
        chunks.append(f"<del>{before[i:j]}</del>")
    if tag in ("insert", "replace"):
        chunks.append(f"<ins>{after[x:y]}</ins>")
print(checksum("".join(chunks)))
