# Adding Features to the Dark Compiler

Build the pinned OCaml toolchain with `./build --ai` and run the already-built
suite with `./run-tests --ai`. Follow [the coding guidelines](coding-guidelines.md)
and [the source organization](../compiler/source-organization.md).

## Start with language behavior

Add a focused failing E2E to `test/fixtures/e2e/` before changing compiler behavior.
Include a representative successful input and the relevant boundary case.
Use `compileerror=` when a failure must occur ahead of time. Native emission
must preserve standalone executables and the selected target's ABI.

## Follow the pipeline

For a new operator, update both the implementation and its `.mli` interface:

1. Add the written syntax in `src/frontend/interpreter/WrittenTypes` and
   the parser's precedence/normalization handling.
2. Add the semantic operation to `src/AST` and resolve it at the written
   and checked frontend boundaries.
3. Update checked preparation, HIR and high-level SSA lowering where the new operation
   needs a distinct representation or ownership behavior.
4. Add the corresponding MIR/LIR operation and define its use/definition facts.
5. Update instruction selection, encoding and runtime helpers for each target
   included in the change.
6. Add the new syntax to formatter/DSL support where it is independently
   observable. Let exhaustive-match compiler warnings identify every affected
   dispatcher rather than adding a catch-all default.

For a standard-library feature, add its Dark implementation to the package
directory under `packages/darklang/stdlib/` or `packages/` and register its repository-relative
path in `library-sources.list` in declaration order. See
[the standard-library layout](../compiler/source-organization.md#standard-library-layout).
The build embeds every registered source in the standalone compiler; no
installation or external source directory is required. Public generic uses
should rely on inference unless explicit type arguments are necessary.

## Validate the final change

Rebuild after source changes. Run the complete applicable host suite and the
verification gates in [verification.md](verification.md). Use another target
only when the task explicitly includes it. Keep verbose artifacts under
`TestResults/`; report bounded failure excerpts and their paths.

Compiler source is in `src/`, translated unit tests and tooling are in
`test/`, and unchanged language/DSL fixtures remain in `test/fixtures/`.

## Submit a pull request

Start a topic branch from `origin/main` in `darklang/compiler`. Once implementation
and applicable validation are complete, commit and review the changes, push the
topic branch to `origin`, and open a pull request against `main` as ready for
review. Use the [PR template](../../.github/PULL_REQUEST_TEMPLATE.md) and start
the description with these three sections in order.

1. **Problem.** Explain what prompted the work and why it matters. For a bug,
   show what happened and what should have happened.
2. **Solution.** Explain the approach and how it addresses the problem.
3. **Implementation details.** Describe the choices and edge cases reviewers
   need to understand.

Then record the reviewed commits, verification, and benchmark results.
Record the local benchmark base SHA and instruction ratio, and explain any
workloads that took more instructions. For an optimization, name the affected
workload and give its measured before-and-after counts.

Maintainers merge from GitHub after approval and a passing `ci/circleci: test`
check. The `test-x64` job must also pass when CircleCI selects it. Review
`benchmark-comparison.md` in the job's Artifacts tab for the aggregate result
and individual slowdowns, including those below the blocking threshold. Link
the report from the PR's Benchmarks section. Bring the branch up to date with
`main` and rerun checks if the base has advanced. Add review fixes as commits
on the existing branch.

### Coordinating merges with optloop

Say **enqueue** to the Codex session that owns a published PR. This approves
the current revision for inclusion in an [integration PR](optimization-loop.md#ordinary-prs).
Only act on an explicit instruction from the user.

1. In the PR's existing worktree, run `optloop enqueue`. The command looks
   up the branch on GitHub and checks that the worktree is clean and its
   HEAD matches the open PR against main. If these checks fail, explain
   the mismatch and stop. Never switch to a different PR or push new work
   to complete this handoff.
2. Reply with the PR link, approved SHA and any outstanding checks. Leave
   the branch alone. The operator can also name a PR explicitly, for example
   `optloop enqueue 42` approves the current GitHub head of #42.
3. The controller waits for source CI, merges that exact commit into the next
   available batch, and verifies the combined tree. A new source commit
   requires another explicit **enqueue**. Use `optloop dequeue 42` to withdraw
   before publication. The controller automatically merges the integration
   PR through GitHub with **Create a merge commit** once the batch passes
   its checks. No second command is needed.

For optloop discovery PRs, review the frozen proposal without rebasing it.
Their verified compiler and test changes reach main through the integration
PR. The automatic merge preserves every optimization and its measured
results. Keep normal CircleCI checks on ordinary PRs, integration PRs
and main. The controller never merges a source PR directly.

## Record reproducible issues

A compiler issue needs a minimal source reproduction, expected and actual
behavior, the affected target or pass, and a focused failing test (or a reason
one cannot yet be committed). Put language and stdlib gaps in the
[source ledger](../porting/README.md); engineering work without a reproducer
belongs in the [roadmap](../project/roadmap.md).

When an issue is fixed, keep the regression test and durable behavior in the
relevant compiler or compatibility document, and remove the issue entry.
Git history retains the investigation.
