# Darklang Benchmarks

Cross-language benchmarking system to measure compiled Darklang performance
against human-audited Rust reference implementations. Other language programs
remain available for diagnostics but do not contribute canonical ratios.
See [APPLICATION-BENCHMARKS.md](APPLICATION-BENCHMARKS.md) for the research and
selection criteria behind full-application workloads.

## Terminal dashboard

Run `./benchmarks/bench dashboard` in a terminal at least 80 columns wide.
It fetches `origin/main` on startup and every five minutes. It reads stored
ARM64 full Cachegrind measurements without switching branches, building or
running benchmarks. A failed fetch leaves the cached view visible until retry.

- The top row shows category counts. Press **1** for applications, **2** for
  application components, **3** for benchmark games, **4** for microbenchmarks
  or **0** for all workloads. Filtering leaves the PR history unchanged.
  At 27 lines or more, the top also shows each category's geometric mean
  instruction ratios. Only audited pairs enter the Rust mean.
- The left column shows Dark instructions and the Dark / Rust and Dark / Roc
  multipliers. Lower is better. A value of 0.500× means Dark used half as many
  instructions. A dash marks an unavailable or stale reference.
- The right column shows the latest 20 PRs that reduced the geometric mean of
  Dark instruction counts. Each row gives the UTC merge date, PR number,
  overall reduction and the benchmark with the largest percentage reduction.
  The dashboard compares each main snapshot with its first parent and skips
  changes to the workload contract or measurement policy. Shallow clones can
  show fewer wins.

Pages advance every 12 seconds. Use **←** and **→** to change pages, **Space**
to pause or resume paging, **r** to refresh and **q** to quit. At 96 columns
you get exact instruction counts and merge times.

```bash
./benchmarks/bench dashboard --interval 60  # refresh every minute
./benchmarks/bench dashboard --offline      # follow the local origin/main ref
./benchmarks/bench dashboard --once         # print all rows once, also the default when piped
```

## Suites

The [workload directories](problems/README.md) define four suites. The
[main comparison](RESULTS.md) leads with applications and reports application
components, benchmark games and microbenchmarks separately. The application
suite covers search, CSV analytics, CSS minification, document comparison,
JSON queries, Markdown rendering, TinyTemplate inventory rendering,
source statistics, Python linting, JavaScript minification, SVG rendering
and static site generation. Only the static site generator runs exclusively
in the standalone application suite.

The [HTTP server benchmarks](server/README.md) include TechEmpower Plaintext
and JSON. Run them separately to measure throughput, latency and memory.

```bash
./benchmarks/run_benchmarks.sh --suite apps full
./benchmarks/run_benchmarks.sh --suite apps all
./benchmarks/run_benchmarks.sh --suite components quick
./benchmarks/run_benchmarks.sh --suite games --list
./benchmarks/run_benchmarks.sh --suite micro full
```

By default, single suites and quick runs write local results only. The apps
suite shows compatible stored Rust measurements. To measure both languages,
validate their output and publish a complete pair to the local reports, run

```bash
for manifest in benchmarks/problems/apps/*/rust/Cargo.toml; do
  cargo fetch --locked --manifest-path "$manifest"
done
./benchmarks/run_benchmarks.sh --suite apps --record-apps full
./benchmarks/run_benchmarks.sh --suite apps --record-apps quick
```

These runs save `references/<track>/applications.json` independently of
regression snapshots. Each row tracks the source and input hashes. Each
application ratio is informational. A geometric mean requires a complete run
and at least one audited pair. The default `--suite all full` measures every
canonical workload and can advance the full snapshot. Verification, reset and refresh require the complete
full profile. Use `quick_check.sh` for quick snapshot comparisons and recording.

Use `all` for every workload at full input size, including the static site generator. For example,
`./benchmarks/run_benchmarks.sh base64_decode` measures just decoding.
`./benchmarks/quick_check.sh --smoke --profile=quick --benchmarks=jql,deriv`
checks two smaller inputs without changing a snapshot.

### Regression workloads

`./benchmarks/run_benchmarks.sh full` and `./benchmarks/quick_check.sh` each
exercise 47 Dark workloads on Linux ARM64. The same 47 enter the full CI
comparison, including the application workloads, components, symbolic
differentiation, Base64 and typed JSON described in the
[implementation notes](IMPLEMENTATIONS.md#regression-workloads).
The five-workload `quick-fast` selection is unchanged.

The [Dark, Rust and Roc table](RESULTS.md) and `./benchmarks/bench status`
read the standard Dark snapshot and independent Rust and Roc measurements.
For example, a Dark / Roc ratio of 0.500× means Dark executed half as many
instructions. A missing or stale reference hides only the affected ratios.
Use `./benchmarks/bench refresh rust` and `./benchmarks/bench refresh roc`
to remeasure the references. For Cargo workloads, populate the cache with
`cargo fetch --locked --manifest-path <workload>/rust/Cargo.toml` first.

The x86-64 tracks retain their 29-workload contracts in `profiles.json`.
`architecture_exclusions` selects membership and `architecture_workloads`
pins individual inputs and expected output by target, including when running
QEMU on ARM64. Remove those pins when resetting the corresponding native and
QEMU snapshots together.

## Unified reference maintenance

`./benchmarks/bench` manages reference measurements and generated comparisons.
Report generation and status inspection run no compilers or benchmarks:

```bash
./benchmarks/bench report          # regenerate every stored track's reports
./benchmarks/bench report --check  # read-only consistency gate
./benchmarks/bench status          # native full-profile stored versions and coverage
```

Install the desired runtime/compiler version, then explicitly refresh that
language when measurement is appropriate:

```bash
./benchmarks/bench refresh ocaml
./benchmarks/bench refresh python --profile quick
./benchmarks/bench refresh all
```

Refreshes build and measure sequentially under Cachegrind. They check exact
stdout, capture compiler/runtime versions and flags, detect source/workload
changes during the run, and atomically replace only the measured language's
snapshot after successful validation. Other languages' files remain intact,
even when stale. A failed build, execution, or output check preserves that
language's old snapshot. In `refresh all`, each successful language is committed
independently before the next; a later failure preserves earlier refreshes.
Supported references are Rust, Haskell, Python, Node, Roc, OCaml 5, Koka, and
the Darklang interpreter. Rust, Roc and Python cover all 47 workloads.
The other reference languages cover the original 29. The interpreter reuses
Dark sources through a compatibility adapter.
See [implementation provenance](IMPLEMENTATIONS.md) for upstream adaptations,
tested toolchains, and algorithm differences. OCaml refresh requires major
version 5. Cargo application builds use `--release --locked --offline`; prepare
cached dependencies beforehand.

GHC, Roc, and Koka are found on `PATH`, or selected explicitly for one refresh:

```bash
./benchmarks/bench refresh haskell --compiler /path/to/ghc
./benchmarks/bench refresh roc --compiler /path/to/roc
./benchmarks/bench refresh koka --compiler /path/to/koka
./benchmarks/bench refresh darklang-interpreter \
  --darklang-interpreter /path/to/dark \
  --darklang-rundir /path/to/prepared-rundir
```

Install toolchains independently; these references do not require additions to
the repository Dockerfile. Native builds run in temporary copies of each
implementation directory, including helper modules. Source hashes cover that
whole directory, excluding compiler outputs. Haskell uses `-O2 -j1
-fno-full-laziness`; Koka uses `-O2 --compile --target=c --jobs=1`.
Roc uses its detected legacy `--optimize --max-threads=1` or current
`--opt=speed --jobs=1` interface. The sources currently target the legacy Roc
syntax and a pinned basic-cli platform; the first build may download it.

The interpreter needs an executable and a prepared runtime directory containing
its package database. To prepare one, run the installed interpreter once with
`DARK_CONFIG_RUNDIR=/absolute/path/to/prepared-rundir/` (for example, `version`),
and check that its database is initialized. Each workload receives a private
copy; the supplied directory is not used for execution. `refresh all` includes
the interpreter only when both interpreter flags are supplied, otherwise prints
an explicit skip. It preflights the installed native toolchains before measuring
any references. Full interpreter runs can be substantially slower than native
runs; use `--timeout` to set a per-workload limit.

`refresh dark` delegates to the existing native full recorder, preserving
Darklang's monotonic rules. `refresh dark --profile quick` delegates to
`quick_check.sh --build`. `refresh all` refreshes references only. Timing is
not yet supported by this maintenance interface; the existing Dark/Rust
`--hyperfine` runner remains available separately.

References live in `references/<architecture>-<profile>-<backend>/<language>.json`.
Darklang and QEMU regression snapshots retain their existing `baselines/`
format and recording rules. `RESULTS.md` indexes generated `reports/*.md`;
`BASELINES.md` indexes independent reference snapshots. Each report contains
absolute instruction counts, per-workload Rust ratios, stored versions,
coverage, geometric means and instruction totals for each suite, and a
combined result for historical comparison. Missing measurements
make that language’s aggregate unavailable; they never shrink the set used for
another language. Unaudited ratios are labeled informational. A stale row is
shown with its stored count but never used in a ratio.

Fresh references carry per-row invocation and source hashes. Changing one
workload invalidates only its affected rows; historical imports that lack row
hashes conservatively require their original whole-suite contract to match.
Historical data retain their original timestamps and contract identities;
unknown Rust versions and build flags are not guessed. `bench import-legacy`
can split historical shared diagnostic files and the old Rust Markdown table
without measurements; it never overwrites an existing independent reference.

`PARITY.json` records the reviewed Dark and Rust sources and workload status.
The audit covers the full and quick inputs, including the algorithms, output
and relevant library differences. For pairs whose review changed their status,
`snapshot_status` preserves the old value in measurement contract hashes.
Reviewed audits for other languages belong in `REFERENCE-PARITY.json`, keyed by
benchmark and language:

```json
{
  "schema_version": 1,
  "benchmarks": {
    "fib": {
      "ocaml": {
        "status": "comparable",
        "source_sha256": "<reviewed OCaml source hash>",
        "rust_sha256": "<reviewed Rust source hash>",
        "reason": "Reviewed equivalent algorithm, workload, result, and optimization opportunities"
      }
    }
  }
}
```

Hashes use the same source digest helpers as measurement: a single main source
for scripts and OCaml, the complete implementation directory for Haskell, Roc,
and Koka, or the complete vendored Rust tree for Cargo inputs.
Audits require human review of equivalence; hashes must not be refreshed merely
to clear a stale status. Instruction ratios include runtime startup overhead
and do not measure elapsed-time speed.

CircleCI runs `bench report --check` and the full parent gate separately.
The report check validates the generated files. The CI benchmark gate builds
both revisions and publishes the full-profile instruction comparison as
`benchmark-comparison.md` in the job's Artifacts tab. Use
`bench verify --against parent` for the local check against the parent's saved
snapshot. See
[verification policy](../docs/contributing/verification.md) for recording and
conflict-recovery rules.

## Prerequisites

Install before running benchmarks:

```bash
# valgrind (instruction count benchmarks)
sudo apt-get install valgrind  # Linux
brew install valgrind  # macOS (may require extra setup)

# hyperfine (timing benchmarks)
brew install hyperfine  # macOS
sudo apt-get install hyperfine  # Linux

# Rust compiler
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh

# Python 3 (used by benchmark orchestration)
python3 --version
```

The development image builds QEMU 11.2.0 user-mode emulators and its instruction
plugin under `/opt/dcb/qemu`. It installs an ARM64 linker and sysroot on x86_64,
and an x86_64 linker and sysroot on ARM64, so either image architecture can run
the compiler's other Linux target.

## Quick Start

```bash
# Record the full profile. Improved Dark suites advance automatically;
# equal suites keep the snapshot; regressed suites are logged and fail.
./benchmarks/run_benchmarks.sh

# Run every benchmark, including diagnostic-only workloads, without recording it
./benchmarks/run_benchmarks.sh all

# Run a specific benchmark
./benchmarks/run_benchmarks.sh fib

# Run with hyperfine for timing instead
./benchmarks/run_benchmarks.sh --hyperfine
./benchmarks/run_benchmarks.sh --hyperfine fib

# Run benchmarks in parallel
./benchmarks/run_benchmarks.sh --jobs 4

# Verify the full profile against the task branch's parent
./benchmarks/run_benchmarks.sh --verify-parent full

# Verify against the best-known canonical snapshot (not task readiness)
./benchmarks/run_benchmarks.sh --verify full

# Stream per-workload details when diagnosing a verification run
./benchmarks/run_benchmarks.sh --verify --verbose full

# Compare an existing run with the task parent's tracked performance
python3 benchmarks/compare_with_parent.py benchmarks/results/<run-directory>

# Establish a Dark baseline after an intentional contract/policy reset
./benchmarks/run_benchmarks.sh --reset-dark-baseline full
./benchmarks/quick_check.sh --reset-dark-baseline

# Validate every reduced Dark/Rust pair and compare instruction counts
./benchmarks/quick_check.sh --build

# On an ARM64 host, measure Linux x86_64 guest instructions with pinned QEMU
./benchmarks/x86_64_check.py measure --output=/tmp/x86-main.json \
  --languages=dark,rust --allow-partial
```

## Targeted compiler benchmarks

Compiler-focused microbenchmarks live under `targeted/`, separate from the
canonical workloads and profiles. Run the JSON and 128-bit
integer/UUID suites together with:

```bash
./benchmarks/targeted/run.sh all /tmp/dark-targeted-benchmarks
```

See [`targeted/README.md`](targeted/README.md) for individual suite commands and
measurement details. These diagnostics do not update canonical benchmark
baselines.

The test executable still provides opt-in JSON compiler profiling. Build it
first with `./build --ai`, then run:

```bash
./run-tests --ai --filter=json \
  --timings-json=/tmp/json-timings.json \
  --codegen-profile-json=/tmp/json-codegen.json
```

The timing output includes exclusive top-level compiler/test phases plus
diagnostic overlapping subphases for JSON planning and ARM64 code generation.
The codegen profile separates metadata analysis, function collection, runtime
helper generation, instruction-list assembly, and the final symbolic peephole
pass.
Suite-context timings split test/preamble planning from stdlib-specialization
and preamble-build overhead. The targeted JSON suite measures scalar, 1 KiB
flat-record, 1 KiB collection, and 64 KiB nested record/sum decodes, executable
size, and leak behavior.

The codegen profile attributes ARM64 generation time by function and reports the
remaining whole-program codegen time separately. Profiling is disabled unless
the output flag is present. These diagnostics do not replace the canonical
full benchmark gate.

## Benchmark Modes

### Parity contract

`PARITY.json` records whether each Dark/Rust source pair is comparable and locks
the SHA-256 hashes of the audited sources. Entries also record the exact
sources after moving positional argument indexes to `Int64`
(`dark_int64_argv_sha256`), migrating calls to parenthesized argument
lists (`dark_parenthesized_calls_sha256`), and spelling integer widths explicitly
(`dark_explicit_integer_widths_sha256`), parenthesizing constructor patterns
(`dark_constructor_patterns_sha256`), using integer Dict keys
(`dark_integer_dict_keys_sha256`), using the public indexed list update
(`dark_public_list_set_at_sha256`), and using prefix swaps and row folds
(`dark_list_swaps_and_folds_sha256`). These reviewed versions share
the same workload contract. `profiles.json` is the single
authority for ordered profile membership, positional argv workloads, and expected
stdout for the `full`, `quick`, and `quick-fast` profiles. Every implementation
reads those workload values from the command line, so profiles select different
sizes without creating different source programs. For multiline application
inputs, `{"input_rows": 64}` expands to one argument before measurement.
The [input loader](infrastructure/application_inputs.py) selects documents
or generates the requested number of CSV records, CSS rules, source files,
Python or JavaScript functions, or SVG shapes.
The snapshot hashes include the resulting text. Every run checks the source
hashes and invocation contract before recording numbers. Every full-profile
program counts toward Dark regressions. Every benchmark has an audited Rust
pair. The full regression averages cover all 47 workloads on ARM64 and all
29 in the x86-64 track. The separate ARM64 application averages cover all 12
applications, including the static site generator. A missing or stale
measurement makes its workload set's average unavailable.

Rust single-file programs are built with `rustc -C opt-level=3`; vendored
multi-file applications use a release Cargo profile with `opt-level = 3` and a
single standardized `benchmark` binary. Dark is built with its
normal native compiler pipeline. Compare the work done on the actual inputs,
including setup, processing, and result validation. The ratios include
differences in idiomatic data structures and library implementations. See the
[workload notes](IMPLEMENTATIONS.md#regression-workloads) for comparison scope.

### Cachegrind Mode (default)

Uses **Valgrind Cachegrind** to count instructions with cache and branch
simulation disabled. The resulting instruction count is deterministic—the same
binary and input produce the same count—without spending time calculating
metrics that the benchmark policy does not consume. Useful for:

- Detecting performance regressions in CI
- Comparing instruction efficiency between languages
- Tracking optimization improvements over time

This is the primary way we are tracking performance.

The `full` profile defines the canonical Dark regression set. On ARM64 both
profiles request one pass through each algorithm. For example, one string
equality round covers all ten cases, and one binary tree exercises construction
and traversal. Keep dependent steps such as N-body integration, successive
derivatives and spectral norm power iterations. Startup and argument parsing
still count, particularly for microbenchmarks. Compare compiler revisions
with the same inputs.

Choose sizes that preserve distinct data and control flow. For example,

- Six-element fannkuch traverses all 720 permutations. LRU performs 300
  requests at capacity 20, including hits, misses, promotions and evictions.
- At seed 42 the last of Huffman's 32 symbols first appears at position
  2,489. Full uses 2,500 symbols and one round trip.
- Four TinyTemplate rows cover both conditional outcomes, both categories
  and all four batch tags. Quick uses two rows for both outcomes and categories.
- Full search uses 120 documents. Document 112 is the first hit for the
  last query, and eight of the nine queries still return results. The
  128-request CSV input reaches all 25 borough and agency groups.
- The full site has 32 posts so the 28-day date cycle still produces ties.

Complete full runs retain their measurements and recording decisions in the run
directory. Targeted runs and `all` are diagnostic. A qualifying improvement or
an explicit reset updates the architecture-specific snapshot and regenerates
the reports from that snapshot and the independent Rust references. Historical
checkpoints and approved resets are documented in [benchmark history](HISTORY.md).

Verification is concise by default: it prints the aggregate decision and result
locations, while retaining per-workload build and measurement logs plus the full
markdown and JSON reports in the timestamped results directory. Pass `--verbose`
to stream those details to the terminal. Other modes retain their detailed output
unless `--quiet` is passed explicitly.

The full runner builds each Dark benchmark once into its results directory.
Its native smoke gate validates those binaries before measurement. Each
Cachegrind run checks the measured program's exit status and exact stdout
without a separate execution. Serial and parallel workers give the measured
program the same initial SIGINT and SIGTERM settings so Dark installs the
same startup handlers. Standalone `quick_check.sh --smoke` compiles
the selection in one batch unless the caller supplies `--prebuilt-dir`.

Dark snapshots live under `baselines/` and contain a schema version, suite and
profile identity, normalized architecture, measurement-policy identifier,
ordered names/counts, full compiler attribution, timestamp, and SHA-256 workload
contract. The contract digest is derived from the ordered profile and relevant
PARITY hashes/statuses. A profile, PARITY contract, Cachegrind-policy, extraction,
schema, or architecture mismatch is never inferred or repaired: the command
fails with explicit reset instructions. Only architectures with a trusted full
run have a snapshot.

Each suite must independently maintain or improve its equal-weight geometric
`current/baseline` instruction ratio. Comparisons group both sets of counts by
the current directory layout, so a change to classification needs no new
measurements. The combined ratio remains available for historical comparison.
Full-profile checks also reject any individual loss of 0.1% or more. Both
checks use exact integer comparisons. Logarithms only display the ratio.
For example, an increase in the applications geometric mean blocks promotion
even if all microbenchmarks improve. Quick comparisons apply the suite checks
without the individual threshold. Snapshots advance as a whole.

### Quick correctness and regression mode

Every problem has one `dark/main.dark` and one `rust/main.rs`. The quick profile
invokes those same sources with reduced argv workloads declared in
`profiles.json`. `quick_check.sh` builds the current Dark compiler, compiles Rust with
the same `rustc -C opt-level=3` setting as the full suite, prepares the standard
library once for Dark builds, and validates both programs’ output during
their respective Cachegrind runs. The entire
selected run is validated before comparison or mutation. A complete improved
`quick` run atomically replaces the whole architecture snapshot; equality passes
without rewriting; regression fails and preserves the stronger snapshot.
Missing, malformed, incomplete, or incompatible snapshots fail and require an
explicit complete `--reset-dark-baseline` run. Rust counts and Dark/Rust ratios
remain correctness/comparison diagnostics and never enter the Dark decision.
Pass `--decision-json=PATH` to retain the machine-readable quick decision;
full runs retain the same document in their generated results directory.

`--fast` uses the declared five-workload `quick-fast` profile and projects those
names from the compatible complete quick snapshot. It applies the same aggregate
pass/fail decision but never advances or resets the complete snapshot. Fast,
targeted, `all`, hyperfine, failed, and partial runs are ineligible for reset.

Use `--benchmarks` to screen one or more quick workloads against their rows in
the established complete snapshot without changing that snapshot:

```bash
./benchmarks/quick_check.sh --benchmarks=tinytemplate \
  --decision-json=/tmp/tinytemplate.json
```

The targeted decision reports exact per-row counts, deltas, and the geometric
ratio for the selection. Its structured output uses `selection_profile:
"targeted"`, `snapshot_action: "targeted-only"`, and `promotion_eligible:
false`. This evidence can rank candidates, but only the complete applicable
architecture tracks can establish a canonical win.

### x86_64 QEMU track on ARM64

`x86_64_check.py` is the canonical cross-architecture quick runner. It compiles
trusted Dark benchmark sources in one batch with `--target=linux-x86_64`, builds
the audited Rust references for the same GNU target, checks exact observable
output, and counts guest instructions with the pinned QEMU TCG plugin. The
track identity includes the architecture, quick profile, QEMU backend, and
measurement-policy version, so its snapshots and decisions cannot be confused
with native Cachegrind evidence.

Measure a clean base with both languages, then a candidate with Dark only:

```bash
./benchmarks/x86_64_check.py measure --output=/tmp/base.json \
  --languages=dark,rust --allow-partial
./benchmarks/x86_64_check.py measure --output=/tmp/candidate.json \
  --languages=dark --allow-partial
./benchmarks/x86_64_check.py compare --baseline=/tmp/base.json \
  --candidate=/tmp/candidate.json --decision-json=/tmp/decision.json
```

A canonical win requires complete output-valid Dark coverage on both commits
and a complete audited Rust reference on the base. Incomplete execution is
reported as `partial-*` and cannot be promoted to a win. Once every workload is
supported, initialize the tracked Dark and Rust snapshots with a complete
measurement using `record --initialize`; later complete runs use
`record --advance`. Rust changes require the separate `--refresh-rust` flag.
Recording regenerates `RESULTS.x86_64.json`, `RESULTS.x86_64.md`, and appends
`HISTORY.x86_64.md`.

### Task-parent verification (`--verify-parent`)

`./benchmarks/run_benchmarks.sh --verify-parent full` is the task-readiness
benchmark gate. It runs the complete suite, compares the measurements with the
architecture-specific snapshot stored by the branch's upstream merge-base, and
fails on a regression in any suite or any individual loss of 0.1% or more. It
prints changed workload rows plus the aggregate `current/parent` ratio in
verbose mode. Quiet mode prints the ratio and highlights individual losses,
including those below the blocking threshold. The check leaves tracked
benchmark files untouched.

Pass `--parent REVISION` to select an ancestor of HEAD explicitly.
`compare_with_parent.py` runs the same comparison against already-retained
measurements.

CircleCI uses `verify_pr_benchmarks.py` with the compiler built from the PR's
merge base or the first parent on `main`. It compiles both benchmark suites with
the same inputs, runs both smoke checks, and measures each workload under
Cachegrind. Byte-identical executables share one measurement. It applies the
same thresholds and writes `report.md` with changed workloads in
slowdown-first order and `decision.json` with every measured count.

### Canonical verification (`--verify`)

`./benchmarks/run_benchmarks.sh --verify full` compares a complete successful
run to the full snapshot using the full-profile rule. Equal and improved runs
without a blocking individual loss pass; regressions fail. It writes only
generated run artifacts (including a machine-readable decision) and leaves the
snapshot, `RESULTS.md`, `BASELINES.md`, and `HISTORY.md` unchanged.

That verification result is a canonical maintenance gate, not task-readiness
evidence or a measurement of the task branch's effect.

Normal full recording writes a decision to the run directory. An improvement
atomically advances the snapshot and regenerates the comparison reports.
Equality preserves the snapshot. A blocking individual loss preserves the
snapshot and returns failure. `--verify-fresh` also fails when the measured
improvement still needs to be recorded.

`--refresh-baseline=rust` is separate from Dark reset/advancement. It refreshes
only the independent Rust reference after a complete successful
run; Rust values do not affect the Dark monotonic decision.

### Diagnostic reference runtimes

The linked comparison reports also show instruction counts and Rust-relative multipliers for
the Darklang interpreter, Node, OCaml, and Python wherever an implementation is
available. These rows are informational: they do not participate in the Dark
baseline decision, verification, or benchmark parity contract. Their
architecture-specific measurements live in
`references/<architecture>-full-cachegrind/<language>.json` and are regenerated
independently:

```bash
./benchmarks/bench refresh darklang-interpreter \
  --darklang-interpreter=/path/to/dark \
  --darklang-rundir=/path/to/prepared-rundir \
  --jobs=4
```

The Darklang CLI currently accepts script arguments but does not expose them to
the executed expression. The diagnostic runner therefore prepares a temporary
copy of each Dark benchmark with its declared `profiles.json` integer arguments
substituted at the `Stdlib.Cli.__Args.int64` boundary. That copy also
translates the compiler's documented interpreter-compatibility spellings where
the interpreter surface differs (including dictionary type
arguments, tuple projections, enum-value qualification, and unwrapping
`Int64.fromFloat64` conversions. Out-of-range conversions still fail.
Each parallel interpreter worker receives a private copy of the prepared
rundir, preventing trace-store lock contention from affecting the measurement.
The runner validates exact stdout before recording the instruction count. The
maintained benchmark sources are not changed. A full interpreter refresh can
take tens of minutes per workload under Cachegrind, so the runner's default
per-workload timeout is one hour. `bench refresh` defaults to one worker;
use `--jobs N` to measure independent references in parallel when CPU capacity
is available. Each workload is isolated and a failed worker preserves the whole
previous language snapshot. Interpreter snapshot identity includes the adapter
source, so changes to compatibility conversions invalidate its counts.

Every diagnostic implementation must match the profile's expected stdout
exactly before its measurement can be recorded. Node, OCaml, and Python consume
the same per-workload arguments supplied by the runner as the Dark compiler.

### Timing Mode (`--hyperfine`)

Uses **hyperfine** to measure wall-clock execution time. Fast but results vary between runs.

## Parallelism (`--jobs`)

Benchmarks can execute concurrently:

```bash
./benchmarks/run_benchmarks.sh --jobs 8
```

The default is `--jobs 1`. The runner builds the current Dark compiler once,
then compiles all selected Dark programs as independent outputs in one process
that prepares the standard library once. The selected job limit applies to
reference-language compilation and measurement. Cachegrind instruction counts
are reproducible when benchmarks run concurrently, so full recording and
verification may use more jobs without changing their counts.
Hyperfine should remain at one job when avoiding timing skew matters.

## Directory Structure

```
benchmarks/
  bench                     # Reference maintenance and report entry point
  run_benchmarks.sh          # Darklang measurement and recording runner
  quick_check.sh             # Complete reduced-workload monotonic gate
  README.md                  # This file
  baselines/                 # Canonical Dark and diagnostic reference snapshots
  profiles.json              # Membership, argv, and expected stdout contract

  infrastructure/
    build_dark_batch.sh      # Compile Dark programs with one prepared stdlib
    build_all.sh             # Compile Dark and Rust implementations
    cachegrind_runner.sh     # Run cachegrind + output validation
    hyperfine_runner.sh      # Run hyperfine timing benchmarks
    result_processor.py      # Generate timing summary
    cachegrind_processor.py  # Generate instruction count summary
    diagnostic_references.py # Refresh interpreter/Node/OCaml/Python counts
    benchmark_baseline.py    # Snapshot contract and exact shared comparison
    history_updater.py       # Monotonic full recorder
    reference_cli.py         # Unified maintenance CLI
    reference_snapshots.py   # Independent reference contracts
    benchmark_reports.py     # Deterministic report generation

  problems/
    apps/                    # Complete application workflows
    components/              # Application and library components
    games/                   # Algorithm challenges
    micro/
      fib/                   # Each benchmark has its own directory
        dark/main.dark       # Parameterized Dark implementation
        rust/main.rs         # Parameterized Rust implementation or Cargo driver
        roc/main.roc         # Roc implementation
        python/main.py       # Python implementation

  results/                   # Benchmark results by timestamp
    YYYY-MM-DD_HHMMSS/
      compiler_version.txt   # Git commit of compiler
      *_hyperfine.json       # Raw hyperfine output
      *_summary.md           # Per-benchmark markdown
      summary.md             # Overall summary
```

## Output Example

After running benchmarks, you'll see output like:

```
| Language | Mean | Stddev | vs Baseline |
|----------|------|--------|-------------|
| Rust     | 45.2 ms | +/- 1.2 ms | baseline |
| Dark     | 89.4 ms | +/- 2.1 ms | 1.98x slower |
| Python   | 2.34 s  | +/- 0.05 s | 51.8x slower |
```

## Adding New Benchmarks

1. Choose a [suite](problems/README.md) and create the workload directory.

   ```bash
   mkdir -p benchmarks/problems/games/new_bench/{dark,rust,roc,python}
   ```

2. Implement in each language:

   - `dark/main.dark` - Dark implementation
   - `rust/main.rs` - Rust implementation
   - `roc/main.roc` - Roc implementation for the three-language comparison
   - `python/main.py` - Python output check

3. Add quick and full arguments and expected stdout under `workloads` in
   `profiles.json`. Record source hashes and comparison status in `PARITY.json`.
   New workloads run by name and through `all`. Append new regression workloads
   to the profile lists after reviewing parity. Review each Dark/Rust
   implementation against both invocations and record relevant differences
   under `audit` in `PARITY.json`. Record complete compatible snapshots for
   the expanded tracks.

4. Run: `./benchmarks/run_benchmarks.sh new_bench`

## Benchmark Guidelines

- **Single-threaded**: All implementations must be single-threaded for fair comparison
- **Same algorithm**: Use equivalent algorithms across languages
- **Same optimization opportunities**: Preserve deliberate constants,
  invariants, and other source-level opportunities present in the Rust
  reference when translating the workload to Dark
- **Immutable Rust references**: Never change Rust to make Dark look more
  competitive; improve Dark or classify the pair as non-comparable
- **Parity re-audit**: Update source hashes only after reviewing the complete
  pair and confirming its algorithm, workload, result, and source-level
  optimization opportunities remain equivalent
- **Output validation**: Every execution is checked against its `profiles.json` expected stdout
- Run each new workload once for Cachegrind. Choose a representative input
  size and avoid loops whose only purpose is to extend elapsed time. Count
  dependent steps such as successive derivatives as part of the workload.
