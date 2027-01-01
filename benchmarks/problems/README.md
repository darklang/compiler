# Benchmark suites

A workload belongs to the directory that contains it. Keep its name unique
across suites and put all language implementations together.

| Directory | What belongs here | Example |
| --- | --- | --- |
| [apps](apps/) | A complete application workflow | The [site generator](apps/static_site/) turns dated posts into a linked HTML site. |
| [components](components/) | Part of an application or library, exercised in isolation | Myers diff searches for an edit path without producing a finished diff. |
| [games](games/) | Standalone algorithm challenges from the Benchmarks Game and similar collections | N-body simulates five bodies and checks the final energy. |
| [micro](micro/) | A single operation, standard-library call, small function or loop | Base64 encoding and decoding measure separate library calls. |

Classify by the work performed. A classic recursion test like Takeuchi still
belongs in `micro`. See [implementation origins](../IMPLEMENTATIONS.md) and
[application selection](../APPLICATION-BENCHMARKS.md) for provenance.

Run `./benchmarks/run_benchmarks.sh --suite components full` from the repository
root. Use `quick` for smaller inputs or add `--list` to inspect the selection.
The [implementation notes](../IMPLEMENTATIONS.md#regression-workloads)
describe the workload inputs, algorithms and limits of each comparison.

The ARM64 regression profiles include 11 applications. They cover search,
CSV analytics, CSS and JavaScript minification, source statistics, Python
linting, SVG rendering, document comparison, JSON queries, Markdown rendering
and templates. The standalone `--suite apps` run adds the static site generator
for 12 applications in total.

## Static site generator

Each port builds a journal from 8 (`quick`) or 32 (`full`) generated Markdown
posts. It parses and sorts posts by descending date and title, escapes HTML,
writes one page per post and a linked index, and prints the sum of the page
checksums. File operations contribute user-space instructions to Cachegrind.
Kernel time and disk latency are outside that metric.

Use `./benchmarks/bench site node --profile quick` to measure a single
diagnostic reference. The same command accepts `python`, `ocaml`, `haskell`,
`roc`, `koka` or `darklang-interpreter` with the usual
[toolchain options](../README.md#unified-reference-maintenance). It checks
the profile output without changing snapshots or remeasuring the other
applications. The runner provides and removes a private working directory.
The interpreter also gets a temporary file-write permission for that directory
in its private copy of the CLI runtime. The compiled Dark and Rust pair
include temporary directory management in their own instruction counts.

Run `./benchmarks/run_benchmarks.sh --suite apps quick` for the diagnostic
suite. To compare both programs on the timed inputs and inspect file parity
on empty and small sites, run from the repository root after `./build --ai`

```bash
site=benchmarks/problems/apps/static_site
./dark --allow-internal "$site/dark/main.dark" -o /tmp/site-dark
rustc -O "$site/rust/main.rs" -o /tmp/site-rust
python3 "$site/check.py" /tmp/site-dark /tmp/site-rust
```

The compiled Dark and Rust programs also accept `INPUT_DIR OUTPUT_DIR` to keep a site. Use an
empty output directory. Each UTF-8 `*.md` input starts with a date such as
`2026-05-01`, then a `# Title` line. The body supports `## Heading`,
`> Quote` and one paragraph per nonempty text line.
