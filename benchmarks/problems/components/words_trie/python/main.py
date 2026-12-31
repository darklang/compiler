"""Count words and query exact frequencies in a low-nibble-first 16-way trie."""
import sys


def slots(word):
    for b in word.encode():
        yield b % 16
        yield b // 16


def frequency(node, word):
    for slot in slots(word):
        if slot not in node:
            return 0
        node = node[slot]
    return node.get("count", 0)


n, vocabulary = map(int, sys.argv[1:])
root = {}
for i in range(n, 0, -1):
    current = root
    for slot in slots(f"word{i * 31 % vocabulary}"):
        current = current.setdefault(slot, {})
    current["count"] = current.get("count", 0) + 1
acc = 1
for i in range(vocabulary, -1, -1):
    acc = (acc * 131 + frequency(root, f"word{i}")) % 1000000007
print(acc)
