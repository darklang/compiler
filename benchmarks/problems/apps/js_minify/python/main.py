"""Fold integer products and shorten the bindings of flat JavaScript functions."""

import re
import sys

TOKEN = re.compile(r'//.*|"(?:\\.|[^"\\])*"|[a-zA-Z0-9_]+|[=*+}]')


def lex(line):
    tokens = []
    for token in TOKEN.findall(line):
        if token.startswith("//"):
            break
        tokens.append(token)
    return tokens


def minify(source):
    names = {}
    output = []
    next_id = 0

    def expression(tokens):
        return "".join(names.get(t, t) for t in tokens)

    for line in source.splitlines():
        match lex(line):
            case []:
                continue
            case ["function", name, *args]:
                names = {param: chr(97 + i) for i, param in enumerate(args)}
                next_id = len(args)
                params = ",".join(names[arg] for arg in args)
                output.append(f"function {name}({params}){{")
            case ["const", name, "=", a, "*", b] if a.isdecimal() and b.isdecimal():
                names[name] = str(int(a) * int(b))
            case ["const", name, "=", *tokens]:
                local = chr(97 + next_id)
                next_id += 1
                output.append(f"const {local}={expression(tokens)};")
                names[name] = local
            case ["return", *tokens]:
                output.append("return " + expression(tokens))
            case ["}"]:
                output.append("}")
            case _:
                raise ValueError("unsupported statement")
    return "".join(output)


if __name__ == "__main__":
    output = minify(sys.argv[1]).encode()
    checksum = 0
    for byte in output:
        checksum = (checksum * 131 + byte) % 1000000007
    print(len(output), checksum)
