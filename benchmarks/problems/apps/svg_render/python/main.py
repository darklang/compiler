"""Parse flat SVG and sample the topmost opaque shape at each pixel center."""

import sys


def tag(line):
    name, *words = line.split()
    attrs = {}
    for word in words:
        key, value, _ = word.split('"')
        attrs[key.removesuffix("=")] = value
    return name, attrs


def parse(line):
    name, attrs = tag(line)
    color = (1 << 24) + int(attrs["fill"][1:], 16)
    if name == "<rect":
        x, y = int(attrs["x"]), int(attrs["y"])
        return y, y + int(attrs["height"]), (x, x + int(attrs["width"])), color
    if name == "<circle":
        x, y, r = int(attrs["cx"]), int(attrs["cy"]), int(attrs["r"])
        return y - r, y + r, (x, y, r), color
    raise ValueError("unsupported element")


def covers(geometry, x, y):
    if len(geometry) == 2:
        left, right = geometry
        return left <= x < right
    cx, cy, r = geometry
    dx, dy = 2 * (x - cx) + 1, 2 * (y - cy) + 1
    return dx * dx + dy * dy <= 4 * r * r


def render(source):
    header, *lines, end = source.splitlines()
    assert end == "</svg>"
    _, attrs = tag(header)
    width, height = int(attrs["width"]), int(attrs["height"])
    shapes = [parse(line) for line in reversed(lines)]
    count = checksum = 0
    for y in range(height):
        active = [s for s in shapes if s[0] <= y < s[1]]
        for x in range(width):
            color = next((s[3] for s in active if covers(s[2], x, y)), 0)
            count += color != 0
            checksum = (checksum * 131 + color) % 1000000007
    return count, checksum


if __name__ == "__main__":
    print(*render(sys.argv[1]))
