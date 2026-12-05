#!/usr/bin/env python3
"""Markdown table of run.py result files: summary.py RESULT.json..."""
import json, sys

print("| build | handler | req/s | p50 ms | p99 ms | RSS steady MB | RSS end MB | errors | load |")
print("|---|---|---:|---:|---:|---:|---:|---:|---:|")
for name in sys.argv[1:]:
    r = json.load(open(name))
    print(f"| {r.get('build', r['mode'])} | {r['path']} | {r['rps']:.1f} | {r['p50_ms']:.1f} | {r['p99_ms']:.1f} "
          f"| {r['rss_steady_mb']} | {r['rss_end_mb']} | {int(r['errors'])} | {r['load1']:.0f} |")
