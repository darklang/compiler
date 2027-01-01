"""Join complaint targets and pivot request outcomes by borough and agency."""

import csv
import sys
from collections import defaultdict


def report(source):
    lookup, requests = source.split("\n\n")
    services = {kind: (agency, int(hours)) for kind, agency, hours in csv.reader(lookup.splitlines())}
    groups = defaultdict(lambda: [0, 0, 0, 0])
    for _, borough, kind, elapsed in csv.reader(requests.splitlines()):
        if kind not in services:
            continue
        agency, target = services[kind]
        totals = groups[f"{borough}/{agency}"]
        if elapsed == "":
            totals[0] += 1
        else:
            hours = int(elapsed)
            totals[1 if hours <= target else 2] += 1
            totals[3] += hours
    return ";".join(",".join([key, *map(str, groups[key])]) for key in sorted(groups))


if __name__ == "__main__":
    print(report(sys.argv[1]))
