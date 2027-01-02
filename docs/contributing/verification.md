# Verification Policy

This policy applies to all agents when they verify a proposed commit, change, fix, workflow update, or integration step.

Verification means both, for the active development target:

- All tests pass.
- Each [benchmark suite](../../benchmarks/problems/README.md) passes its regression gate and each full-profile workload stays below the individual loss threshold.

Before building, CircleCI compares the Dark benchmark sources, shared application
input files and application input generator with the PR base. An intentional change
to a canonical Darklang workload or its inputs requires explicit maintainer
review of the exact change. Reference implementations, benchmark infrastructure,
profiles, and generated results can change through ordinary review.

The active target is the host unless the work explicitly declares another
target. For ordinary host-target compiler changes, the default verification
commands are:

```bash
./build --ai
./run-tests --ai
dune runtest
python3 scripts/check_compiled_leaks.py
./benchmarks/run_benchmarks.sh --verify-parent full
```

Full verification keeps terminal output concise so automated callers do not
consume context on repeated per-workload details. Full build and measurement
logs, the markdown report, and decision JSON remain in the reported results
directory. Use `--verbose` when interactive diagnosis needs streamed details.

The compiled leak check builds canonical and diagnostic Dark benchmarks with leak
instrumentation and runs their quick and full workloads, and does the same for
each program in `test/fixtures/leak-gate/` (expected stdout in its `.out`):
bugs that need a whole file compiled together, such as stdlib code inlined
into it, show there and not in E2E tests. It requires the expected stdout, a
zero exit code, and empty stderr for each run.

When validating a separate Dune build directory, select its compiler explicitly
with `python3 scripts/check_compiled_leaks.py --compiler /path/to/build/default/bin/dark.exe`.
The default uses the checkout's `dark` wrapper.

The CircleCI `test` job checks temporary-path hygiene and generated benchmark
reports, builds the compiler, runs the host suite once in a single process,
and checks compiled programs for leaks. It also runs `dune runtest` for native regression and
tooling checks, including the differential testing workflow. Full-suite timing
remains diagnostic because other work on the host can affect elapsed time.

CircleCI runs the full host suite on native ARM64 and the x86-64 division and
syscall smoke tests under pinned QEMU. It also runs the native x86-64 suite
when the diff touches `src/backend/x64/`, `src/backend/binary/`,
`src/memory/RuntimeDataLayout.ml` or its interface, `Dockerfile`, or
`dependencies.lock`. For a task
branch, the diff starts at its merge base with `main`. For a push to `main`, it
starts at the previous branch revision or the first parent when the push base is
unavailable. Static release builds cover both targets on `main` and on branches
that change `tools/static/` or `dependencies.lock`.

The Linux ARM64 job exports the syscall E2E case for `macos-arm64` and
`macos-x86_64`. The `smoke-macos` job signs both executables on an Apple Silicon
runner and checks the exit status, stdout and stderr declared in the fixture.
Rosetta runs the x86-64 executable.

The benchmark command compares the retained measurements with the snapshot
stored by the task branch's upstream merge-base and reports each suite and the combined
`current/parent` ratio. Its default parent is
`git merge-base HEAD @{upstream}`. For a branch tracking its published topic
branch, pass `--parent "$(git merge-base HEAD origin/main)"` explicitly.
This local check validates the snapshot's workload contract. Record verified
improvements according to the benchmark snapshot rules below.

When a PR appends workloads, the local check still requires valid measurements
for the entire new profile. It compares all parent rows after validating the
ordered parent membership and the current source and input contracts for
those rows. The new rows have no stored parent counts. CI builds each new
source with both compilers and compares all rows. Existing workloads continue
to use the sources from their respective revisions.

CircleCI builds both revisions and measures the canonical full profile on the
same worker. PRs compare with their merge base with `main`. Runs on `main`
compare with the commit's first parent. Both versions must pass the smoke gate.
For byte-identical workload executables, one measurement provides the count for
both. The same aggregate and individual thresholds apply to the paired counts.

The benchmark step runs after a successful compiler build even if a later
test step failed. Open the `test` job's Artifacts tab for
`benchmark-comparison.md` and the machine-readable `pr-benchmarks.json`.
The report also appears in the benchmark step's log and is available from
`test-x64` when selected. Rows with more instructions appear first. For example,
a workload rising from 1,000 to 1,001 instructions is marked **Blocking
regression** even if the suite improved overall. A rise from 2,000 to 2,001
is marked **Slowdown** and can pass when every suite is equal or improved.

The same job runs the [optimization robustness probes](../../benchmarks/targeted/README.md#optimization-robustness)
in both compiler batches. Its independent gate publishes `optimization-robustness.md`
and `optimization-robustness.json`. Review new gaps and any coverage exemption
alongside the canonical comparison. For a new optimization, measure an independent
example and its equivalent source variants before implementation, then include
the paired counts and an explanation of any misses in the PR.

`./benchmarks/run_benchmarks.sh --verify full` instead compares with the
best-known compatible canonical snapshot. It is not the task-readiness gate and
agents must not report its ratio as the task branch's performance result.

The E2E runner compiles up to 8192 compatible value-equality checks together by
default, enough for every compatible contiguous group in the current corpus.
The runner combines the original comparison trees into 32-bit result words.
Named upstream cases share one executable and each run in a fresh process. Use `--e2e-batch-size=1` for a singular diagnostic
baseline, or another value through 8192 for batch-size experiments. Timing JSON
records the configured size, logical/eligible test counts, physical executions,
batch count, splits, batched logical tests, and largest observed batch. A
split means the runner retried a batch after a compilation or execution
failure. A false bit alone never triggers a retry.

Use `--compilation-report=FILE` for function-level diagnostics. The report
groups SSA bodies, allocated functions and ARM64 translations by target,
function ID, name and a fingerprint of their representation. ARM64 fingerprints
include code generation flags. Each row gives the production count and first
producer. Allocated and ARM64 rows also count requests for executable output
and name the first consumer. An allocated body with zero links may have
contributed to inlining or analysis.

Each entry in `products[].producerIds` indexes a row in `units`. Separate
invocations have separate IDs, even for retries of the same file. The unit
identifies the source, compilation phase and applicable native flags. For
preamble specialization and checked program requests, `missing` lists concrete
instances absent from the incoming registry and `available` lists those already
supplied. These are direct requests, including those exposed by local generics.
They exclude further dependencies discovered while expanding the requested
library bodies. A `prepared input` unit counts loaded bodies, so exclude its
IDs when counting work performed in this run.

ARM64 rows break down translations by reason. `libraryBody` counts preparation,
`noMatchingLibrary` includes profiling and unsupported modes, `missingBody`
means the library lacks the function ID, `differentBody` means the same ID has
a different LIR object, and `differentSymbols` means symbol bindings differ.
For example, 20 links, one library translation and two local translations
mean 18 links used prepared code. The fingerprints are diagnostic and
never drive compilation. Collect wall times separately because fingerprinting
every body adds work.

Agents may run narrower checks while developing a change, but a change is not verified until the full verification policy has passed or the agent explicitly reports why full verification could not be completed.

`./build --ai` bounds build diagnostics and retains a complete failed log under
`TestResults/ai/`. `./run-tests --ai` performs no build; it bounds test failure
summaries and retains complete failed test output in the same directory. Search
those artifacts for the relevant diagnostic instead of reading them in full.

ARM64 compiler optimizations include x64 parity under the
[agent change rules](../../AGENTS.md#change-rules). For other work, a feature
developed for one target may land after that target's applicable tests and
benchmarks pass; an architecture outside the declared scope is not an
integration blocker. Cross-target parity work must name every target in scope
and is a dated audit of those targets at that revision, not a permanent
requirement that future changes validate every architecture.

Calling two targets "at parity" never widens the default verification scope.
Each later change validates the target being developed; it validates another
architecture only when that architecture is explicitly part of the change.

On an ARM64 host, Linux x86_64 tests are explicit and execute generated ELF
binaries through the pinned QEMU installation:

```bash
./build --ai
./run-tests --ai --target=linux-x86_64
```

On an x86_64 host, `--target=linux-arm64` runs the ARM64 suite through
`/opt/dcb/qemu/qemu-aarch64` the same way.

Omitting `--target` validates the worker’s native architecture. Conversely, an x86_64-target change
must pass the x86_64 suite and its relevant x86_64 benchmark gate; a host ARM64
run is required only when ARM64 is also declared in scope.

Verification mode compares the full run with the compatible
architecture-specific canonical Dark snapshot, not `RESULTS.md`. It compares
products of positive instruction counts separately for each suite and exact integer
counts for each benchmark. An individual loss of 0.1% or more fails even when
the equal-weight geometric `current/baseline` ratio is below 1. A smaller loss
can pass only when every suite is equal or improved. The task agent must establish
that such a loss cannot be avoided before handoff. Read-only verification does
not modify tracked benchmark files.

For the [Herdr optimization loop](optimization-loop.md), a discovery PR
preserves the read-only verification measurements for review. Keep it
frozen at that revision. The integration PR runs the checks again on
current main and owns the recording step below for each optimization. Merge
only the integration PR after review, preserving the individual commits.

When a compiler change improves aggregate full-profile performance, run
`./benchmarks/run_benchmarks.sh full` in recording mode and commit the updated
Dark snapshot and generated `benchmarks/RESULTS.md`; commit all reports changed by `./benchmarks/bench report`. Rust refreshes store
independent reference JSON; `BASELINES.md` is now a generated reference index. Recording advances
only on aggregate improvement without a suite or blocking individual regression and
leaves the stronger snapshot/results on regression.
Generated reports (`RESULTS.md`, `BASELINES.md`, and `reports/*.md`) are
presentation artifacts. After resolving source and snapshot conflicts, run
`./benchmarks/bench report` and stage the regenerated files. Never hand-merge
reports. Regeneration requires no new Darklang improvement and performs no
measurement. Never combine snapshot rows by hand: select a complete compatible
snapshot under its recording rules, or remeasure if neither snapshot describes
the merged sources. A Darklang snapshot may advance only under its existing
recording rules; report regeneration cannot approve or promote it.

Reference upgrades use `./benchmarks/bench refresh LANGUAGE`. They update only
that language's validated snapshot and regenerate the reports. Output failures
preserve its old snapshot; missing implementations are explicit coverage gaps.
Reference versions and stale measurements do not affect Darklang regression
checks. Review algorithm parity when changing a reference implementation or a
canonical workload.

`./benchmarks/bench report --check` checks deterministic report consistency
without writing files or running benchmarks.

When reporting verification, include the exact commands run, whether they
passed or failed, and any residual risk. Report the task-parent comparison's
`current/parent` ratio as the branch performance result; do not relabel the
verification command's `current/baseline` ratio as branch-relative.

For Linux x86_64 benchmark validation on an ARM64 worker, use the
canonical `benchmarks/x86_64_check.py` quick track. DCB measures the exact base
with Dark and audited Rust, measures the candidate with Dark, and retains the
structured comparison outside either worktree. A `partial-*` decision is useful
diagnostic evidence but is never a verified win. Run both the host full gate
and the x86_64 QEMU gate only when both targets were explicitly included in the
change; each declared target must pass its own gate.
