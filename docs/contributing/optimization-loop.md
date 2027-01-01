# Running compiler optimization investigations in Herdr

Run the controller in a dedicated Herdr shell on the Linux development host.
It needs Python 3.11+, Git, Herdr, Codex, Agentglass, GitHub CLI access to
`darklang/compiler`, and the ordinary build and benchmark tools. Keep this
checkout available while workers are using the script. Alternatively install
a stable copy with `install -m 755 scripts/optloop.py ~/.local/bin/optloop`
and use `optloop` for the commands below.

```sh
python3 scripts/optloop.py start --workers 2
```

Starting authorizes Codex sessions to edit compiler code, commit, push topic
branches and create ready-for-review PRs. Maintainers retain merge control.
The foreground process displays a dashboard. From another pane in the same
repository, run any of the following commands with the same script.

| Command | Effect |
| --- | --- |
| `status` or `dashboard` | Print a snapshot or watch for updates |
| `pause` | Suspend dispatch and automatic rebase requests. Active agents continue. |
| `resume` | Resume dispatch in the running controller |
| `drain` | Stop dispatch, wait for current workers and switch to paused |
| `prioritize fft` | Move an unassigned loss to the front |
| `skip fft` | Exclude it from future assignments |
| `show 1` | Read OPT 1's explanation, PR link, exact counts and both multiplier changes |
| `history fft` | Read progress, attempts and PR events |
| `retry fft` | Requeue a skipped or completed investigation with its prior notes |
| `retire 7 "workspace lost"` | Park an abandoned unpublished worker after checking its pane |

The controller polls Herdr every 20 seconds and refreshes main and GitHub
roughly every 90 seconds. It starts with tinytemplate, fannkuch and mandelbrot
when they are losses, then orders audited native full-profile losses by Dark
instructions divided by Rust instructions. Equal ratios favor the larger
absolute gap. Explicit priorities take precedence. Reruns require `retry`,
even if a merged improvement leaves the workload behind Rust.

Each assignment gets a sibling worktree at the fetched main commit and a
background workspace. Codex reports its phase and claims an area such as
`list-reuse`. Identical claims are exclusive through review. Workers check
related PRs and coordinate overlapping areas themselves. The three-hypothesis
budget is part of the worker brief. Use the pane to redirect an agent or
resolve a question. Herdr idle, unknown and blocked states retain the slot
until the agent explicitly parks or publishes. Publishing frees a slot for
the next loss even when several PRs are awaiting review. Rebasing a PR
uses an active slot again. With two or more workers and losses still queued,
at least one slot stays available for investigations. Use `start --workers 3`
for the maximum of three active workers. The default is two.

## Reading the dashboard

Each worker claims an area with a short explanation of the compiler change,
for example `claim list-reuse "Reuse list nodes when their last owner releases them."`
The explanation stays visible across phase updates. Once published, the
dashboard shows the PR title or claim, the first sentence of its Solution
section, the instruction change and the Dark/Rust and Dark/Roc multipliers.
The controller compares the published head with its merge base using the same
reference counts on both sides. These numbers stay on screen during a rebase
until the replacement head is published. Herdr notifications and workspace
metadata include the comparisons. A custom workspace label is preserved.

The main table ranks every full-profile workload by Dark/Rust instructions.
Green ↓ means Dark executed fewer instructions, red ↑ means more, and =
means equal. A change from 1.100× to 0.900× goes from 10% more instructions
to 10% fewer. A dash indicates missing or stale reference data. Roc is
informational. Only audited Rust losses enter the queue.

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

## Verification and publication

Workers use `run COMMAND ARGS...` for expensive targeted commands. Two slots
are shared across worktrees. Agentglass, load, process and memory checks may
defer work further. A single worker at a time can run `verify`. This requires
a clean committed change with the current main as an ancestor and benchmark
files matching main. It runs the [host gates](verification.md), records the
full native snapshot and regenerates reports. Logs are retained under
`TestResults/optloop/<commit>/`. Investigate every loss and commit the
generated results before running `publish "title" TestResults/pr.md`.
Publication requires a recorded target improvement, the exact verified Git
tree and unchanged base. The only permitted changes are in `src/`, `test/`,
the native full Dark snapshot and generated reports. These checks cover
the controller's commands. The interactive sessions still have ordinary
shell access.

Keep the worker pane open for PR maintenance. The controller checks CI and
review status and asks an idle assigned worker to rebase when main advances.
Follow the [review workflow](workflow.md), including checking the remote tip
before rebasing, restoring generated files to the new base for verification,
and supplying the saved tip via `publish ... --lease SHA` after a rewrite.
Review feedback, CI failures and missing workers need attention in Herdr.
The controller never merges or deletes worktrees.

## Recovery

Ctrl-C stops the controller and leaves workers running. Restart with
`start --workers 2` from the same repo to recover the SQLite queue and locks
under the common Git directory's `optloop/` directory. Only one controller
can run per repository. Inspect the indicated workspace before retrying a
failed launch, since the prompt may already have arrived. Launch failures
pause dispatch. Resume after resolving the issue or retiring the abandoned
job. Close finished workspaces and remove obsolete worktrees manually after
checking for useful uncommitted changes.
