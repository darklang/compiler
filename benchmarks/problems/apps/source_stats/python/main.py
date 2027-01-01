"""Classify source lines by language, respecting quotes and block comments."""

import sys
from collections import defaultdict


def scan(line, python, block):
    quote = None
    code, comment = False, block
    i = 0
    while i < len(line):
        char = line[i]
        if block:
            if line.startswith("*/", i):
                block = False
                i += 1
        elif quote:
            if char == "\\":
                i += 1
            elif char == quote:
                quote = None
        elif line.startswith("#" if python else "//", i):
            comment = True
            break
        elif not python and line.startswith("/*", i):
            comment = block = True
            i += 1
        elif char not in " \t":
            code = True
            if char in "\"'":
                quote = char
        i += 1
    return block, 1 if code else 2 if comment else 3


def report(tree):
    languages = {"rs": "Rust", "js": "JavaScript", "py": "Python"}
    groups = defaultdict(lambda: [0, 0, 0, 0])
    for file in tree.split("\n@@\n"):
        path, *lines = file.split("\n")
        name = languages[path.rsplit(".", 1)[1]]
        counts = groups[name]
        counts[0] += 1
        block = False
        for line in lines:
            block, kind = scan(line, name == "Python", block)
            counts[kind] += 1
    return ";".join(",".join([name, *map(str, groups[name])]) for name in sorted(groups))


if __name__ == "__main__":
    print(report(sys.argv[1]))
