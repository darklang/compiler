"""Parse flat stylesheets, shorten values and group adjacent identical declarations."""

import sys


def parts(source, delimiter):
    return [s.strip() for s in source.split(delimiter) if s.strip()]


def parse(source):
    for block in parts(source, "}"):
        head, body = block.split("*/")[-1].split("{")
        declarations = []
        for decl in parts(body, ";"):
            prop, value = decl.split(":")
            declarations.append((prop.strip(), value.strip()))
        yield parts(head, ","), declarations


def compact(prop, value):
    if prop in ("color", "background-color"):
        value = value.lower()
        if len(value) == 7 and value.startswith("#") and value[1::2] == value[2::2]:
            return "#" + value[1::2]
    if prop in ("margin", "padding"):
        sides = ["0" if s == "0px" else s for s in value.split()]
        if len(sides) == 4 and sides[1] == sides[3]:
            sides.pop()
            if sides[0] == sides[2]:
                sides.pop()
                if sides[0] == sides[1]:
                    sides.pop()
        return " ".join(sides)
    return value


def minify(source):
    rules = []
    for selectors, declarations in list(parse(source)):
        selectors = [s.replace(" > ", ">") for s in selectors]
        declarations = [(p, compact(p, v)) for p, v in declarations]
        if rules and rules[-1][1] == declarations:
            rules[-1][0].extend(selectors)
        else:
            rules.append((selectors, declarations))
    output = []
    for selectors, declarations in rules:
        body = ";".join(p + ":" + v for p, v in declarations)
        output.append(",".join(selectors) + "{" + body + "}")
    return len(rules), "".join(output)


if __name__ == "__main__":
    count, output = minify(sys.argv[1])
    checksum = 0
    for byte in output.encode():
        checksum = (checksum * 131 + byte) % 1000000007
    print(count, checksum)
