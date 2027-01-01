"""Exercise constant-time LRU promotion and eviction with two deterministic key streams."""
import sys
from collections import OrderedDict


def advance(seed):
    return (seed * 1103515245 + 12345) % (1 << 31)


capacity, requests = map(int, sys.argv[1:])
cache = OrderedDict()
a, b, hits = 0, 1, 0
for _ in range(requests):
    a, b = advance(a), advance(b)
    x, y = a % (capacity * 10), b % (capacity * 10)
    cache[x] = x
    cache.move_to_end(x)
    if len(cache) > capacity:
        cache.popitem(last=False)
    if y in cache:
        hits += 1
        cache.move_to_end(y)
print(hits, requests - hits)
