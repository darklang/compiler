"""Decode a typed coordinate array with alternating field order and sum all three axes."""
import sys
import json

pairs, runs = map(int, sys.argv[1:])
pair = '{"x":2.0,"y":0.5,"z":0.25},{"z":-0.5,"x":1.25,"y":3.0}'
source = '{"coordinates":[' + ",".join([pair] * pairs) + ']}'
total = 0
for _ in range(runs):
    points = json.loads(source)["coordinates"]
    total += int(4 * sum(p["x"] + 2 * p["y"] + 4 * p["z"] for p in points))
print(total)
