# Running compiler optimization investigations in Herdr

Run the controller in a dedicated Herdr shell on the Linux development host.
It needs Python 3.11+, Git, Herdr, Codex, Agentglass, GitHub CLI access to
`darklang/compiler`, and the ordinary build and benchmark tools. Keep this
checkout available while workers are using the script. Alternatively install
the four modules together and use `optloop` for the commands below.

```sh
mkdir -p ~/.local/lib/optloop ~/.local/bin
install -m 755 scripts/optloop.py scripts/optloop_review.py scripts/optloop_integrate.py scripts/optloop_suite.py ~/.local/lib/optloop/
ln -sfn ~/.local/lib/optloop/optloop.py ~/.local/bin/optloop
```

```sh
python3 scripts/optloop.py start --workers 2
```

Starting authorizes Codex sessions to edit compiler code, commit, push topic
branches and create ready-for-review PRs. The running controller automatically
merges its own verified integration PRs when GitHub checks pass.
The foreground process displays a dashboard. From another pane in the same
repository, run any of the following commands with the same script.

| Command | Effect |
| --- | --- |
| `status` or `dashboard` | Print a snapshot or watch for updates |
| `pause` | Stop dispatch, review, publication and new merge requests. Running checks can finish. |
| `resume` | Resume reviews and integration. Discovery resumes automatically at eight outstanding candidates. |
| `drain` | Stop dispatch, wait for current workers and switch to paused |
| `prioritize fft` or `prioritize suite-passes` | Move an unassigned investigation to the front |
| `skip fft` | Exclude it from future assignments |
| `show 1` | Read OPT 1's explanation, PR link, exact counts and both multiplier changes |
| `enqueue` | Approve the current branch's published PR for the next available integration batch |
| `enqueue 42` | Approve the current GitHub head of ordinary PR #42 by number |
| `dequeue 42` | Withdraw approval before publication without changing the source PR |
| `approve ID HEAD "reason"` | Admit an exception for the exact revision printed by `show ID` after maintainer review |
| `reject ID HEAD "reason"` | Remove that revision from consideration without closing its PR |
| `retry-batch ID` | Retry a held integration after resolving the blocker |
| `history fft` | Read progress, attempts and PR events |
| `retry fft` | Requeue a skipped or completed investigation with its prior notes |
| `retire 7 "workspace lost"` | Park an abandoned unpublished worker after checking its pane |

The controller polls Herdr every 20 seconds and refreshes main and GitHub
roughly every 90 seconds. It starts with tinytemplate, fannkuch and mandelbrot
when they are losses, then orders audited native full-profile losses by Dark
instructions divided by Rust instructions. Equal ratios favor the larger
absolute gap. Explicit priorities take precedence. After landing, a workload
that still trails Rust can receive a different optimization. Workers get the
earlier findings. Parked or closed attempts need an explicit `retry`.

Discovery stops taking assignments above eight outstanding optimizations.
At eight or fewer, the controller automatically fills available slots unless
paused or draining. An open discovery PR counts once through review and
integration, including when its author is updating it. A rejected candidate
remains outstanding until closed. A merged batch retires all its members
even if the original PRs are still open. Already running workers can finish.

Each assignment gets a sibling worktree at the fetched main commit and a
background workspace. Codex reports its phase and claims an area such as
`list-reuse`. Identical claims are exclusive through review. Workers check
related PRs and coordinate overlapping areas themselves. The three-hypothesis
budget is part of the worker brief. Use the pane to redirect an agent or
resolve a question. Herdr idle, unknown and blocked states retain the slot
until the agent explicitly parks or publishes. Use `start --workers 3`
for the maximum of three active discovery workers. The default is two.
Review and integration share one separate serialized process.

## Reducing test time

Compiler-speed investigations optimize the full host test suite by reducing
the work it does. Parallelization, caching, memoization and persisted reuse
are separate projects. Do not change test selection, default batch settings,
expectations, validation, diagnostics or optimization coverage to save time.

After two runtime assignments, optloop prefers one compiler investigation.
The controller rotates through the least recently attempted areas, with one
active at a time. Both types share the worker limit, backlog and claims.
Explicit priorities take precedence.

| Assignment | What to investigate |
| --- | --- |
| `suite-passes` | Compiler passes doing unnecessary work across tests |
| `suite-setup` | Redundant test and library setup or preparation |
| `suite-runner` | Unnecessary work constructing executables or running tests |

Follow the [profiling guide](compile-time-optimization.md) and review previous
speedups first. Start with a full host profile. Drill into a hot phase with
repeated focused measurements and count the operations removed. For example,
show how many functions skipped an unnecessary analysis, then check that
the analysis still runs whenever it can affect the result. Explain the
cause and evidence in the PR and include reproduction commands.

During verification the normal host test step writes timing and outcome JSON.
The controller builds the exact parent in a disposable checkout and runs the
same full suite there. These are the commands for each checkout, using
separate output paths.

```sh
./build --ai
./run-tests --ai --timings-json=TestResults/ai/timings.json --results-json=TestResults/ai/results.json
```

Check the PR and `optloop show ID` for suite seconds, logical tests, physical
executions, splits and the largest parent phases with invocation counts.
Phase times can overlap. Full logs and both JSON files stay under
`TestResults/optloop/<commit>/` and its `parent/` directory.
The controller checks for missing E2E cases, lost passes, reduced counts,
filters and mismatched targets or batch settings. New tests are allowed.
All generated programs must remain equal or improve on instructions.

**Human verification is required for every compiler speedup.** A maintainer
checks that the tests still exercise the same behavior and the measured work
really disappeared. Review the phase breakdown, repeated measurements, noise
and any change in test counts. Confirm no work was shifted to a cache or
another thread. A faster wall clock alone grants no approval.

After human verification, record the decision with
`optloop approve ID HEAD "what was verified"` using the full revision shown
by `optloop show ID`. A changed head or edited PR evidence requires a new
decision. The approved revision joins the normal automatic integration flow.

## Reading the dashboard

Each worker claims an area with a short explanation of the compiler change,
for example `claim list-reuse "Reuse list nodes when their last owner releases them."`
The explanation stays visible across phase updates. Once published, the
Overview shows the PR title or claim, instruction change and Dark/Rust
multipliers for runtime work. Compiler work shows the before and after
test-suite time in seconds and its percentage change. Press Tab or `o` for Operations, including worker states, the
queue, discovery threshold and activity. Each tab keeps its scroll position.
Use `b` to jump to benchmarks and `h` for PR history. The detailed `show ID`
and `history NAME` commands retain both Rust and Roc measurements.
The controller compares the published head with its merge base using the same
reference counts on both sides. The dashboard separates individual discovery
results, the current integration batch and landed batches. Only measurements
from main change its geometric means. Herdr notifications and workspace
metadata include the comparisons. A custom workspace label is preserved.

The main table ranks every full-profile workload by Dark/Rust instructions.
Green ↓ means Dark executed fewer instructions, red ↑ means more, and =
means equal. A change from 1.100× to 0.900× goes from 10% more instructions
to 10% fewer. A dash indicates missing or stale reference data. Roc is
informational. Only audited Rust losses enter runtime discovery. Suite time never
contributes to the Rust or Roc ratios.

The header shows the geometric mean of the per-workload instruction ratios
on main. Each workload has equal weight. For example, 0.5× and 2× together
give 1×. If any reference is missing, that language's mean is unavailable.
PR history compares each published revision with its own base over the whole
suite, including workloads other than the target. An open PR's result is a
separate comparison and does not change the main numbers. On upgrade, the
controller restores the last cached revision per PR and then records every
publication. `optloop history fft` includes the mean changes for that job.

Wide terminals show raw counts alongside the ratios. Scroll with the mouse
wheel, ↑/↓ or `j`/`k`. Page Up and Page Down move a screen at a time. Press
`h` for PR history, `g` for the top or `G` for the end. Refreshes preserve
your scroll position. `optloop status` prints all benchmarks at once.
Redirected output omits terminal control sequences, and `NO_COLOR` disables color.

## Compile-time checks for runtime optimizations

The worker [profiles the pass](compile-time-optimization.md) and alternates
fresh parent and candidate compilations on both the target and an independent
representative input. Record the medians, sample ranges and workload for each.
If any end-to-end median grows by more than 5%, check for host contention,
find the extra work and optimize the implementation in the same session.
Preserve the cases covered and generated code quality. Repeat the comparisons
on all inputs and verify the final revision. For example, 1,000 ms to 1,060 ms
requires another pass even if the resulting program runs faster.

If the worker cannot meet the budget, park an unpublished attempt with the
timings and findings. For an existing PR, report the blocker to the maintainer
and leave the published revision unchanged. Existing backlog follow-ups are
assigned manually to their original sessions.

## Frozen discovery and admission

Use `run COMMAND ARGS...` for expensive targeted commands. Two slots are
shared across worktrees. Agentglass, load and memory checks may defer work.
Only one full verification runs at a time. On a clean committed compiler
change based on current main, `verify` runs the [host gates](verification.md)
and the read-only full parent comparison. The controller reads the individual
Cachegrind files from that run, checks the compiler revision, and saves the
measurements alongside the queue. Logs stay in `TestResults/optloop/<commit>/`.

Discovery PRs are evidence for integration. Leave all tracked benchmark
files unchanged. Prefix the discovery tip's commit subject with `[skip ci]`
before verification. Use `publish "title" TestResults/pr.md` on that exact
revision. Discovery PRs remain visible on GitHub and stay at their measured
base when main advances. Only the discovery push carries the CircleCI skip
marker. The integration branch and main run their normal pipelines.
Old PRs with recorded snapshots remain eligible. Only compiler and test
changes from discoveries enter a batch. Keep raw experiments out of Git.

For runtime discoveries a fresh read-only Codex review receives the source/test diff and PR evidence.
The controller checks the PR head, verified tree, workload contract, CI and
measurements. Only an exact verified discovery revision with the skip marker
and saved local measurements may omit CircleCI. Earlier discovery PRs still
require successful CircleCI tests, including native x64 for x64 backend edits.
A generated-code regression fails admission for either kind of work.
Compiler-speed work requires [human verification](#reducing-test-time).
Runtime work must improve its target. Automatic admission also requires all of the following.

- For runtime work, at least 1% fewer target instructions or a 0.1% lower
  full-suite geometric mean. For example, a 0.5% target win with a 0.2%
  suite win qualifies.
- A general transformation, independent example, tests of semantic boundaries,
  measured pass cost and at most 5% end-to-end compile-time growth on each
  representative input. Missing evidence needs maintainer review.
- ARM64 and x64 parity through the same shared transformation or equivalent
  backend implementations. An ARM64-only patch requires review of existing
  x64 coverage or a specific ISA constraint.
- A low-risk independent assessment. Memory ownership, reference counting,
  calling conventions and broad compiler changes need human review.

The dashboard separates worker follow-up (for example missing x64 work,
patch conflicts, small gains and evidence about sensitive file edits) from
human verification. Both remain blocked. A file path alone identifies no
particular defect. Review the actual changed behavior and document which
ownership, lifetime or calling convention invariant is still uncertain.
This distinction creates no new queue or approval.
Use `show ID` to see the reason and full revision. Approval applies only to
that revision and evidence. A new head or edited PR body requires reassessment.
An admission decision does not submit a GitHub approval. The controller and
workers share a local trust boundary and normal shell access.

## Ordinary PRs

Use the [one-word Codex handoff](workflow.md#coordinating-merges-with-optloop)
from any linked worktree of the controller repository. A separate clone does
not share the queue. An explicit **enqueue** is the user's local approval of
the exact PR head. It neither posts a GitHub review nor overrides repository
protections. No ordinary PR is selected automatically.

Drafts, outstanding change requests and missing or failed CircleCI checks
keep a PR waiting. Eligible ordinary PRs go first in the next available batch,
which may also include approved optimizations. A published batch keeps its
place. The controller fetches the PR ref, checks its SHA and creates a merge
commit preserving the original author and commits. It never pushes to the
source branch. An ordinary change can have identical benchmark results.
A conflicting source patch or a failed isolated check goes back to the owner.

The controller rechecks each approved revision before publication and
before merge. If the head changes, resolve any issues and explicitly enqueue
the new head. Withdrawing local approval after publication stops automatic
merge and leaves the published integration PR for inspection. Ordinary PRs do not count toward the discovery threshold.

## Integration

One worker takes up to five approved changes, including a smaller final
group. In a disposable worktree on current main, it merges each ordinary PR
and applies each discovery's compiler and test delta as a separate commit.
Source conflicts go to the review inbox.
First, build and measure main itself and refresh the dashboard for that
revision. A merged compiler change may have left the committed snapshot
out of date. Use the fresh measurements for the first step and for the
overall comparison. If main already improved from 120 to 100 instructions
and the first step reaches 80, credit the optimization with a 20% win.
The first generated report also includes the earlier change on main.
Before applying the next change it builds the current compiler, measures the
full suite against the preceding step and records the complete matching
snapshot and generated reports. On the final step it runs all host gates
against main and also checks the incremental change. Verification and
recording must agree. Each runtime target must improve in its own step and
remain better than main. No workload may regress. For a manually approved
compiler speedup, the integrator compares the full test suite against the
preceding commit, includes the measured times in history and the PR, and
retains an unchanged runtime snapshot when instruction counts are equal.
Suite times are diagnostic under contention.

The worker amends each temporary source commit to include that step's
measurements. This gives one published commit per optimization. The recorder
embeds the pre-amend SHA. The commit message names it as `Measured-Revision`
and a local `refs/optloop/measured/<sha>` retains the exact measured source.
Only the completed branch is pushed. The PR lists each step's target win,
geometric means and every changed benchmark. For example, consecutive counts
of 100, 80 and 72 show a 20% win followed by a 10% win.
A failed group is split for isolation. A failing singleton goes to a maintainer.

Only one integration PR is outstanding. When main advances, only that batch is
rebuilt from its pinned revisions. A changed remote tip, external edits or a
publication error stop the batch for inspection.

The running controller merges only the integration PR it published. It
checks that the repository, branch, PR number, tested head, current main and
all member approvals still match. GitHub must report a clean, mergeable PR,
passing CircleCI and no outstanding review requirements or change requests.
The controller requests a merge commit with the exact tested head SHA through
GitHub. It never uses an administrator override or schedules a deferred merge.
A confirmed merge retires the pinned revisions and makes room for the next
batch. The source PRs are never direct merge targets. After merge, close
superseded discovery PRs during cleanup.

## Recovery

Ctrl-C stops the controller and leaves workers running. Restart with
`start --workers 2` from the same repo to recover the SQLite queue and locks
under the common Git directory's `optloop/` directory. Only one controller
can run per repository. Inspect the indicated workspace before retrying a
failed launch, since the prompt may already have arrived. Launch failures
pause dispatch. Resume after resolving the issue or retiring the abandoned
job. Close finished workspaces and remove obsolete worktrees manually after
checking for useful uncommitted changes.
