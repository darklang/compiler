# Differential compiler testing

The native OCaml differential testing tool constructs typed compiler ASTs, formats them with
`ASTPrettyPrinter`, and compares generated native programs with
`darklang-interpreter eval`. The interpreter defines the expected result;
the differential testing tool contains no evaluator.

## Campaigns

Build the pinned toolchain and put `darklang-interpreter` on PATH:

```bash
./build --ai
./scripts/install-darklang-interpreter.sh
./differential-test --seed 1234 --depth 6 --timeout-ms 2000
```

`./differential-test` runs until interrupted. It creates a campaign worktree when launched
from the primary coordination checkout. Before each compilation, it writes
`current.dark` under its ignored `differential-test-results/` directory. A finding preserves
the original program and diagnostic, then runs deterministic syntax reduction.
Every smaller candidate is parsed and executed through both the interpreter
and compiler. A reduction must preserve the result type and failure category.
Programs rejected by the interpreter are skipped; a missing or timed-out
oracle stops the campaign rather than being reported as a compiler discrepancy.

The generator covers scalar literals, tuples, lists, dictionaries, records and
updates, Option/Result patterns, guards, lambdas, generic functions, bounded
direct and mutual recursion, interpolation, Blob, DateTime, and Stream values.
The final observation is Int64 or Bool. The reducer operates on the compiler's
parsed syntax and removes expressions, declarations, match arms and guards.
Unicode source ranges are converted to byte offsets before splicing.

## Replay and bounded runs

The executable can be used without the interactive controller:

```bash
_build/default/tools/differential-testing/main.exe --seed 1234 --limit 100 --artifacts /tmp/differential-test
_build/default/tools/differential-testing/main.exe --replay /tmp/differential-test/finding.dark
_build/default/tools/differential-testing/main.exe --minimize /tmp/differential-test/finding.dark
_build/default/tools/differential-testing/main.exe --generate 100 --seed 1234 --artifacts /tmp/generated
```

`--interpreter PATH` selects the oracle. `--generate` writes programs without
running either implementation. All process timeouts are in milliseconds.
Replay exits successfully only when both implementations accept the source
and agree. Minimized sources are written next to the input as `.min.dark`.

## Approved fixes

After reduction, the controller shows the source, expected result and actual
result. It asks before launching Codex in a separate fix worktree. Codex adds a
failing E2E test, fixes the compiler and commits, without landing.

The controller fetches the integration branch before starting a fix and stages
the fix in a sibling worktree. The default tracking ref is `origin/main`, and
`--integration-ref REMOTE/BRANCH` selects another base branch in `darklang/compiler`.

The controller verifies the clean commit with a full build, complete host test
suite, a paired benchmark run against the exact parent, and replay. It builds
the differential tester from that commit, shows the evidence, and asks before
pushing the exact fix commit to a topic branch and opening a pull request as
ready for review. Declining keeps the fix in its local worktree. Publishing
requires Git credentials for the task branch and an authenticated GitHub CLI.

After the PR opens, the next campaign uses the tester built from the fix.
Before creating another fix branch, the controller waits for the PR to merge and
fetches the integration ref until it contains the PR's merge commit. This also
handles squash merges, which assign a new commit SHA. A PR closed before merging
ends automated fixing and leaves the finding and fix worktree available.
