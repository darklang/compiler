"""Decode a typed coordinate array with alternating field order and sum all three axes."""
import json
import sys
from typing import NamedTuple


class Point(NamedTuple):
    x: float
    y: float
    z: float


class Document(NamedTuple):
    coordinates: list[Point]


def decode(fields):
    return Document(**fields) if "coordinates" in fields else Point(**fields)


pairs = int(sys.argv[1])
pair = '{"x":2.0,"y":0.5,"z":0.25},{"z":-0.5,"x":1.25,"y":3.0}'
source = '{"coordinates":[' + ",".join([pair] * pairs) + ']}'
doc = json.loads(source, object_hook=decode)
print(int(4 * sum(p.x + 2 * p.y + 4 * p.z for p in doc.coordinates)))
