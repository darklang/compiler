#!/usr/bin/env python3
"""Markdown table of run.py result files: summary.py RESULT.json..."""
import json, sys

print("| build | handler | req/s | p50 ms | p99 ms | RSS start→end MB | errors | load | note |")
print("|---|---|---:|---:|---:|---:|---:|---:|---|")
for name in sys.argv[1:]:
    r = json.load(open(name))
    note = ""
    if r.get("dead"):
        note = f"server died after {r['elapsed']:.0f}s: {' '.join(r.get('server_errors', []))[:60]}"
    handler = f"{r.get('method', '')} {r['path']}".strip()
    print(f"| {r.get('build', r['mode'])} | {handler} | {r['rps']:.1f} | {r['p50_ms']:.1f} | {r['p99_ms']:.1f} "
          f"| {r['rss_start_mb']}→{r['rss_end_mb']} | {int(r['errors'])} | {r['load1']:.0f} | {note} |")
