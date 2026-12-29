# Understanding the compiler port

The status report counts declarations and tests directly from the complete
imported interpreter corpus in `upstream/`. `scripts/update-ledger.py` writes it
to `TestResults/porting/ledger.md`; CI keeps it as an artifact.
Every `.dark` file under interpreter `packages/` and
`backend/testfiles/execution/` is included at the revision in
[`sources.yaml`](../../porting/sources.yaml).

`upstream/` isn't committed. `./build` runs `scripts/fetch-upstream`, which puts
darklang/dark's `packages/` at that revision there, byte for byte, from a fetch
cache in `~/.cache/darkc/dark`.

After `./build --ai`, run `scripts/repin-upstream REVISION` to change the pin.
It syncs the files, migrates test annotations and discovers which declarations
compile before rebuilding for the test trials. Review and commit the generated
[`upstream-selection.tsv`](../../porting/upstream-selection.tsv) with the pin.
It lists only exceptions. For example, `Darklang.Cli.Terminal.getSize` uses
the replacement in `packages/darklang/cli/terminal/size.dark`. An unlisted
declaration uses its upstream body.

[Discovery](../../tools/ledger/discover_selection.ml) checks replacement
contracts, tries duplicate trait implementations in order and removes failing
imports. It retries because removing a dependency can break its callers.
It checks both library scopes before replacing the file. A re-pin records
new losses in [`accepted-regressions.tsv`](../../porting/accepted-regressions.tsv)
for review. To refresh the choices after changing compiler support or a
supplement at the same pin, run the following commands.

```bash
./build --ai
scripts/repin-upstream --selection-only
./build --ai
```

The first build supplies the discovery tool. The second embeds the new choices.
Library preparation type-checks the selected bodies and replacement contracts
once. A broken selection fails compilation. An excluded declaration stays out
until the next refresh. CI reports the recorded choices without rediscovering
them or comparing them to main.

Decisions about tests live in
[`upstream-annotations.tsv`](../../porting/upstream-annotations.tsv), one
line per test: the path below `upstream/`, the test's qualified name and the
decision, separated by tabs. Rows are ordered by path, then by the item's line;
`update-ledger.py` puts them in that order and `--check` fails when they aren't. Assertions and top-level expressions are named by
line (`Module.assertion@12`). There are no file-level exclusions:

- No annotation runs the test.
- `error-message compile: "diagnostic" reason=diagnostic-difference`
  selects a runnable negative test with an accepted compiler diagnostic and
  required phase (`compile` or `runtime`), preserving the upstream expectation.
- `blocked: tag` skips a test awaiting compiler support.

Imported tests take no expected-failure rows. `run-tests` writes each imported
test's result (pass, fail, or skip with its reason) to
`TestResults/upstream-tests.json`, and their failures don't fail the run. On a
PR, CI runs `scripts/upstream-test-gate`, which fails only for tests that passed
on main; main's results are cached under its commit by main's own CI runs.

Reasons are short tags from the [glossary](../../porting/compiler-reasons.json).
The [import guide](upstream-import.md) describes source selection and validation.
An annotation naming an item its source does not have is an error, so a re-pin
reports every decision that needs moving. Named tests containing multiple
assertions remain one case. Test discovery and counting do not require successful compilation.

Existing adapted fixtures remain compiler regression tests. They are not used
to infer counterparts, partial test coverage or ambiguous source equivalence.
Execution receipts from `--results-json=...` belong to their individual runs;
source dispositions alone never claim successful execution. Receipts include
`expected_failure_class` (`aot-rejection`, `missing-support`, `upstream-bug`, or `none`) so a
passing rejection contract is distinguishable from an ordinary passing program.

## Update and check

Build the native adapters with `./build --ai`, then run:

```bash
python3 scripts/update-ledger.py
python3 scripts/update-ledger.py --check
```

Use `--build-dir=...` for a separate Dune directory. Every run checks that
`upstream/packages` has the Git tree id recorded as `upstream_packages_tree` in
`sources.yaml`. To also compare every imported source byte for byte with the pin:

```bash
python3 scripts/update-ledger.py --check --upstream /path/to/interpreter
```

The check reads committed Git blobs, ignoring dirty and untracked interpreter
files, and verifies the complete source scope. `dune runtest` runs the ledger
and source inventory tests. `scripts/check-porting` checks the source tree
and test annotations, obtaining a pinned checkout when none is supplied.
The generated status page and declaration report stay under `TestResults/`.

Language and parser capability assessments remain in
[`language-features.yaml`](../../porting/language-features.yaml) and
[`parser.yaml`](../../porting/parser.yaml). Partial, missing and excluded
capabilities require explanatory notes. Interpreter host builtin assessments
and their explicit binding locations remain separately maintained in
[`builtins.yaml`](../../porting/builtins.yaml); host-language F# tests are outside
this Dark source import.

The source inventory also reports the pinned choices in
`TestResults/porting/declarations.tsv`. For an optional local comparison,
run `scripts/porting-regressions MAIN_DIR` with a previous report directory.
Use `_build/default/tools/ledger/check_sources.exe --native .` to compile
the selected library with and without test helpers.

When `--trial-upstream` and `--results-json=PATH` are supplied together, the
runner runs only pending imported tests, and flushes each completed outcome to `PATH.jsonl` and logs the current
test before compiling it. These are execution receipts for investigation, not a
maintained ledger. They preserve completed results if an unsupported test hangs
or terminates the compiler process.
