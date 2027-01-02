# Dark Compiler — Codex instructions

Follow the [shared repository rules](AGENTS.md) and the [pull request workflow](docs/contributing/workflow.md).

## Sandbox Git access

Use HTTPS when checking out this repository in a sandbox:
`git clone https://github.com/darklang/compiler.git`. The sandbox proxy supplies
GitHub credentials for HTTPS; SSH remotes require separate network, host-key,
and authentication setup. For an existing checkout, switch before fetching:
`git remote set-url origin https://github.com/darklang/compiler.git`.
Use HTTPS for fork remotes as well.

## Task worktrees

At the start of every Codex session, including one that resumes an existing
task, and before starting another task in the same session, check the worktree
root, branch, and working tree status. Run
`git fetch origin refs/heads/main:refs/remotes/origin/main` before starting work.
If the fetch fails, stop and report the failure.

If the current worktree is on `main` or belongs to another task, create a
dedicated task branch from the fetched `origin/main` in a separate worktree
beside the checkout.

For an explicit **enqueue** request, follow the
[PR handoff](docs/contributing/workflow.md#coordinating-merges-with-optloop)
from the owning worktree. Preserve the approved head and skip branch updates.

Whenever syncing a task branch, including during review, skip the update
if it already contains `origin/main`. Fast-forward with
`git merge --ff-only origin/main` when possible. If the histories diverge,
use `git rebase origin/main` even after opening a pull request.

Before rebasing a published task branch, stop and ask for direction if the
branch is shared or history rewrites are prohibited. Otherwise, fetch the
task branch and save its tip for the push. Stop if the fetch fails or the
remote has commits missing locally.

```bash
branch=$(git branch --show-current) &&
git fetch origin "refs/heads/$branch" &&
expected=$(git rev-parse FETCH_HEAD) &&
git merge-base --is-ancestor "$expected" HEAD
```

Preserve uncommitted changes. If they block the update, set them aside safely
and restore them afterwards. Follow the [shared Git workflow](AGENTS.md#git-workflow)
to resolve conflicts and finish the rebase. Do not create a merge commit as
an automatic fallback. Before starting work, confirm that
`git merge-base --is-ancestor origin/main HEAD` succeeds.

Reuse the same worktree across turns on the task. Keep review updates on the
published task branch and use a separate branch for a new task.

## Pull requests

For every completed task with lasting repository changes, open a pull request
as ready for review unless the user requests a local-only handoff. Review and
commit the changes, run the applicable [verification checks](docs/contributing/verification.md),
then push the task branch to `darklang/compiler` and target `main` in the pull
request. Use the [PR template](.github/PULL_REQUEST_TEMPLATE.md) for the description.
If the task already has a pull request, push follow-up commits to its existing
branch. Push normally unless a rebase rewrote published task commits. In that
case, use the remote SHA recorded before rebasing.

```bash
git push --force-with-lease="refs/heads/$branch:$expected" origin "HEAD:refs/heads/$branch"
```

If the lease fails, stop and inspect the remote changes. Never use `--force`
or refresh the lease just to retry. Maintainers merge through GitHub after
review and required CI checks pass. The optloop controller has standing
authorization to merge its own verified integration PRs through GitHub.

In the completion report, give the outcome, commit, pull request URL, exact
validation commands, and any failing or pending checks. If publication is
blocked, give the reason and the local worktree path. Report benchmark results
against the task parent when applicable.

Use the [session PR reminder](AGENTS.md#open-prs-from-this-session) for open
PR links in the report. Check each saved URL directly so switching branches
doesn't hide earlier PRs.

```bash
gh pr view "$url" --json number,title,url,state,isDraft,mergeable,mergeStateStatus,reviewDecision,statusCheckRollup
```
