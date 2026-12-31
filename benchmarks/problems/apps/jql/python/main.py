"""Query nested repository records and serialize the projected columns."""
import sys
import json


def checksum(text):
    acc = 0
    for b in text.encode():
        acc = (acc * 131 + b) % 1_000_000_007
    return acc


def project(doc, group):
    value = doc
    piped = False
    for i, part in enumerate(group.split('"')):
        if i % 2:
            value = [item[part] for item in value] if piped else value[part]
        elif part in ("|>", "<|"):
            piped = part == "|>"
        elif part:
            raise ValueError(part)
    return value


rows = [{"id": i, "name": f"repo-{i}", "owner": {"login": f"user-{i}"}}
        for i in range(int(sys.argv[1]))]
doc = json.loads(json.dumps({"items": rows}, separators=(",", ":")))
cols = [project(doc, group) for group in sys.argv[2].split(",")]
print(checksum(json.dumps(cols[0] if len(cols) == 1 else cols, separators=(",", ":"))))
