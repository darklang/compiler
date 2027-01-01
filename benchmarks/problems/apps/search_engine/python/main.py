"""Build weighted posting lists and rank Boolean queries over tab-separated documents."""

import sys


def build_index(source):
    index = {}
    for doc, row in enumerate(source.split("\n")):
        title, body = row.split("\t")
        for field, weight in [(title, 3), (body, 1)]:
            for word in field.lower().split():
                hits = index.setdefault(word, [])
                if hits and hits[-1][0] == doc:
                    hits[-1][1] += weight
                else:
                    hits.append([doc, weight])
    return index


def merge(left, right, op):
    hits = []
    i = j = 0
    while i < len(left) and j < len(right):
        a, b = left[i], right[j]
        if a[0] == b[0]:
            if op != "exclude":
                hits.append((a[0], a[1] + b[1]))
            i += 1
            j += 1
        elif a[0] < b[0]:
            if op != "intersect":
                hits.append(a)
            i += 1
        else:
            if op == "union":
                hits.append(b)
            j += 1
    if op != "intersect":
        hits.extend(left[i:])
    if op == "union":
        hits.extend(right[j:])
    return hits


def search(index, query):
    def weighted(term):
        hits = index.get(term, [])
        weight = 10000 // (1 + len(hits))
        return [(doc, score * weight) for doc, score in hits]

    matches = []
    for clause in query.lower().split("|"):
        first, *terms = clause.split()
        group = weighted(first)
        for term in terms:
            if term.startswith("-"):
                group = merge(group, index.get(term[1:], []), "exclude")
            else:
                group = merge(group, weighted(term), "intersect")
        matches = merge(matches, group, "union")
    matches.sort(key=lambda hit: (-hit[1], hit[0]))
    best = ",".join(f"{doc}:{score}" for doc, score in matches[:5])
    return f"{len(matches)}[{best}]"


if __name__ == "__main__":
    index = build_index(sys.argv[1])
    print(";".join(search(index, q) for q in sys.argv[2].split(";")))
