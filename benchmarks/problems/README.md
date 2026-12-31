# Benchmark suites

A workload belongs to the directory that contains it. Keep its name unique
across suites and put all language implementations together.

| Directory | What belongs here | Example |
| --- | --- | --- |
| [apps](apps/) | A complete application workflow using a real codebase | TinyTemplate 1.2.1 compiles templates and renders an inventory report. |
| [components](components/) | Part of an application or library, exercised in isolation | Myers diff searches for an edit path without producing a finished diff. |
| [games](games/) | Standalone algorithm challenges from the Benchmarks Game and similar collections | N-body simulates five bodies and checks the final energy. |
| [micro](micro/) | A single operation, small function or loop | String equality compares short and long strings with different mismatch positions. |

Classify by the work performed. A classic recursion test like Takeuchi still
belongs in `micro`. See [implementation origins](../IMPLEMENTATIONS.md) and
[application selection](../APPLICATION-BENCHMARKS.md) for provenance.

Run `./benchmarks/run_benchmarks.sh --suite components full` from the repository
root. Use `quick` for smaller inputs or add `--list` to inspect the selection.
