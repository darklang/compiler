# Targeted Compiler Benchmarks

These diagnostic suites isolate compiler/runtime subsystems. They are separate
from the audited application workloads in `../problems`, do not participate in
the canonical `full` profile, and never update its baselines.

The Python driver invokes the native compiler CLI. Schema version 2 reports
cold compiler process time, including stdlib setup. It requires Python 3 and
the built compiler. The standalone driver also accepts `--samples`, `--timeout`
and `--compiler` flags:

```bash
python3 benchmarks/targeted/measure.py all /tmp/dark-targeted-benchmarks
```

Run one suite and write its measurements to a JSON file:

```bash
./benchmarks/targeted/run.sh json /tmp/json-benchmark.json
./benchmarks/targeted/run.sh integer128 /tmp/integer128-benchmark.json
```

Run every targeted suite into one directory:

```bash
./benchmarks/targeted/run.sh all /tmp/dark-targeted-benchmarks
```

Each case is compiled once for measurement, checked for its exact expected
output, sampled seven times, and compiled separately with leak checking. Results
include compilation time, executable size, median runtime, normalized operation
cost where applicable, and leak-check status.

The `integer128` suite covers signed and unsigned arithmetic, comparisons and
bitwise operations, decimal parsing/formatting, UUID parsing/formatting,
generation and equality, and collection storage/copying. It is intended to
measure the fixed-block `Int128` and `UInt128` representation and guard its
arithmetic, textual-boundary, UUID, ownership, and collection costs.

## Optimization robustness

Each group under [test/fixtures/robustness](../../test/fixtures/robustness/) contains a runnable Dark program
and equivalent source variations in [robustness_cases.py](../../test/fixtures/robustness/robustness_cases.py). For example,
`bitmap` counts free slots after reserving alternate positions. One variant
names the list size before calling `List.repeat`. Both must print 1024 for
2049 slots. A large instruction difference exposes sensitivity to a binding.

Build the native compiler with `./build --ai` first. Use a fresh output directory.

```bash
python3 benchmarks/robustness.py --group bitmap map-fold --output TestResults/probes
python3 benchmarks/robustness.py --parent-compiler ../parent/_build/default/bin/dark.exe \
  --output TestResults/paired-probes
```

Omit `--group` for all groups. The standalone command prepares the standard
library once per supplied compiler. Without a parent it reports differences
between equivalent programs and checks their answers. Generated sources,
binaries, `robustness.md` and `robustness.json` remain under the output directory.

CircleCI appends the same generated programs to the two full compiler batches.
Each native binary runs under Cachegrind with the group's arguments and exact
expected stdout. Identical binaries with identical inputs and expected answers
share a measurement. The estimate for the **30 second incremental budget** adds
per-source compiler timers to measurement time. Shared preparation, compiler
builds and shell overhead are excluded. An overrun is advisory. Performance
decisions use instructions.

- A wrong answer, unsuccessful build or failed measurement fails the job.
- A variant fails if its instruction count increases by over 5% against its parent.
  This includes the direct program. Existing gaps between variants are visible
  without failing a PR that leaves them unchanged.
- If a variant used to be within 5% of the direct form, a slowdown taking it
  above 105% of both direct counts also fails. Improving only the direct
  program cannot break the gate.
- The canonical comparison retains its own thresholds and snapshots.

### Adding coverage

Write the probe before changing the compiler. Use a workload independent of
the motivating benchmark. Vary one source choice at a time and include at
least two variations. Each edit must match once. Derive the expected output
independently and make the result observable. Keep cases small enough to run
on every PR. Put semantic boundaries such as a live old list, a trapping
callback or a combining character in E2E tests. Check their language behavior
without requiring a speedup.

PRs touching OCaml passes, native backends or the SSA, native or source
preparation pipelines must change probe sources or declare coverage in a
commit trailer. To reuse a group, add a final paragraph such as
`Robustness: bitmap` to a commit. For refactoring, correctness fixes or
compile-time work, use a reason such as `Robustness-Exempt: Only renames the
internal type registry`. Run `python3 benchmarks/robustness.py --check-coverage
"$(git merge-base HEAD origin/main)"` to check committed changes. Reviewers
verify that the declared group covers the change or approve the exemption.
Include paired counts in the PR and explain any optimization that only helps
its motivating benchmark.

## Standard-mode compilation latency

The compile-latency probe starts a fresh compiler process for every sample and
compiles a representative program through the ordinary CLI. It therefore does
not benefit from the batch compiler's prepared context or in-process caches:

```bash
./build --ai
python3 benchmarks/targeted/compile-latency/measure.py \
  --output /tmp/dark-compile-latency.json
```

The JSON result records both end-to-end process wall time and the compiler's
reported pipeline time for every sample, together with their medians, the
source hash, and compiler commit. This separates standard-library/process setup
from work on the requested program. It is a diagnostic latency measurement
rather than the canonical runtime-performance gate.

## List array and fusion diagnostics

The independent `list-array` comparison uses built Debug compilers from two
worktrees and pinned QEMU instruction counts. It checks unique reuse, surviving
old versions, and a captured-list persistent fallback. Both compilers receive
the exact same source files. Each case also runs with leak checking. Reports
include source/assembly hashes, commit and dirty-state attribution, instruction
counts, compile times, and executable sizes. They do not update canonical
snapshots; single compile-time samples are diagnostic, not a timing gate.
Build both compilers before starting the comparison; changing either assembly
during measurement invalidates the run. Completed cases are saved incrementally,
but only a report with `complete: true` covers all `requested_cases`.
Normal execution must succeed for both compilers; leak checking must succeed
for the candidate. Baseline leak-instrumentation failures are reported and
retained in JSON independently of the ordinary instruction comparison.
Cross-target execution controls additionally cover empty/singleton inputs,
retained aliases, scalar captures, and callback-effect ordering.

```bash
python3 benchmarks/targeted/list-array/compare.py \
  --baseline=/path/to/baseline-worktree --candidate=/path/to/candidate-worktree \
  --target=arm64 --output=/tmp/list-array-arm64.json
# Repeat with --target=x86_64 and a different output file.
```

`large-unique` and `large-shared` exercise the mapped-array loop kernels with
64-element source literals. The report includes individual native wall-time
samples and their median when the requested target matches the Linux host
(`--native-runs`, default 5). These timings include process startup; use the
repeated workloads, not tiny controls, to assess mapping syscall costs.
`runtime-unique` and `runtime-shared` construct 256/257-element repeats using
function-parameter counts. `runtime-small` exercises lengths 0–3 for 10,000
iterations to expose mapping overhead above process-startup noise;
`cross-function` routes the same workload as `main` through a selected
map/reverse helper and must retain the closed pipeline's instruction count;
`runtime-effects` checks count/value evaluation,
callback order, and normalization of zero and huge negative counts on both
targets.

`map-fold` maps and folds the same prebuilt 1,024-element vector 1,024 times.
It isolates SSA fusion over an ordinary list passed into a function.
`branch-unique` exercises consuming transformations on mutually exclusive
paths. `branch-shared` retains the original list after a scalar join, requiring
a copy only on the mutating path. Both alternate branches over 1,000 iterations
with 128-element runtime buffers and require candidate leak checks on both
native backends.

`update-bulk` and `update-prepend` update slot 1 of a 1,024-element range
or repeatedly prepended list 100 times. By default the harness disables
inlining on `update-*` so the accumulator crosses a helper call on every
iteration. Pass `--inline-updates` to repeat the comparison with the normal
inliner. This also tests ownership of a list projected from a checked result
when the helper is inlined. `update-shared`
also sums the original range after the loop. Its sum must remain 524,800
while the updated list sums to 524,799. `update-borrowed` starts each
update from the original range and adds the value read back from every
result. Its total includes the original sum and 1 through 100.

`update-join` makes an extra update on even iterations before passing
the selected list to the next update. `update-swap` exchanges two lists
on each iteration and writes to only one. `update-mutual` passes the list
between two mutually recursive helpers in different argument positions.

`update-rows` replaces a row of a skew list with a borrowed list that stays
live across iterations. `update-strings` starts with a vector of shared
strings and writes a freshly formatted string on each iteration. Both
checksums fall from 2,048 to 2,047 after the first update. The string
measurements include formatting the replacement.

`update-projection` reads a scalar counter and a list from the same record.
`update-select` forwards a choice between two nested tuples, passing the
same parent twice. Both must produce 524,799. The read-only control
`read-projection` alternates between two distinct live records and sums
10,000 list lengths to 150,000. It also honors `--inline-updates`.

`update-fallback` returns the input on a failed checked update and the
replacement list on success. `update-fallback-alias` reverses the arms
and refers to the input through an alias. Both must produce 524,799.
`update-fallback-invalid` always fails and preserves the original sum of
524,800. `update-fallback-rows` keeps a borrowed replacement row live across
all updates and checks the total row length of 2,047.

`update-exclusive` updates 100 slots across 31 leaves of a fresh range.
The two mutually recursive helpers pass the list in different argument
positions and the final sum is 480,250. `update-exclusive-shared` keeps
the input alive and must also include its original sum of 524,800.
`update-exclusive-skew` starts with 1,024 copies of 2 and chooses between
two updates on each iteration. Its final sum is 1,898.

`update-scalar` folds the final list inside the loop and returns the
checksum 480,250. Its shared counterpart `update-scalar-shared` also
reads the original range and must return 1,005,050. `update-scalar-strings`
replaces one of 1,024 shared strings and folds the list to 2,047. It
measures moving the list while retaining normal element cleanup.

`update-multi` alternates writes between the ranges 1..1,024 and
2..1,025 by swapping the two arguments on each recursive call.
`update-multi-tuple` returns the swapped lists in a pair before the
recursive call. Both checksums are 1,006,024. `update-multi-shared`
also sums the original first range and must return 1,530,824.

On ARM64 Linux, use `--profile-updates` to compile the update cases
separately with allocation accounting at 0, 1, and 100 iterations. Subtracting
the zero-iteration run isolates the first update. The difference between the
other two runs covers the next 99 updates (149 for `update-join`). These
counts include any surviving checked result wrapper and the indexed read in
`update-borrowed`. The JSON includes call counts for each run. To avoid
rebuilding the standard library
for each sample, pass `--prepared-stdlib BASELINE CANDIDATE` with the files
produced by each checkout's `./dark prepare -o FILE`. Compile times then
exclude preparation.

`update-early-drop` reads the length of one range before a branch and
builds a second range on the long path. Only the length must survive.
`update-descendant` changes slots 512 and 1 on different leaves while the
original root survives. `update-slice` returns the last two elements of
a 16,384-element range. `update-managed` replaces a nested list that other
slots still reference. `update-record` and `update-tree` keep a snapshot
while updating a scalar field or a path to the leftmost leaf.

`mapped-buffer.dark` is a candidate-only internal probe: compile with
`--allow-internal --emit-result --leak-check` and expect `5376` with no leaks.

The separate allocator probe must print `434` with no leak report on a compiler
supporting this storage class. It deliberately inspects allocator contents and
is not a source-semantics benchmark. On the persistent baseline it prints `1431`.

```bash
./dark --allow-internal --emit-result --leak-check --disable-opt-inline \
  benchmarks/targeted/list-array/storage-probe.dark -o /tmp/list-array-probe
/tmp/list-array-probe
```
