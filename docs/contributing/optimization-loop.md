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
until the agent explicitly parks or publishes. At most three investigations
and open PRs combined are reserved. One PR and two workers can coexist.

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
