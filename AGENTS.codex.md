# Dark Compiler — Codex instructions

Follow the [shared repository rules](AGENTS.md) and the [pull request workflow](docs/contributing/workflow.md).

## Task worktrees

At the start of every Codex session, including one that resumes an existing
task, and before starting another task in the same session, check the worktree
root, branch, and working tree status. Run
`git fetch origin refs/heads/main:refs/remotes/origin/main` before starting work.
If the fetch fails, stop and report the failure.

If the current worktree is on `main` or belongs to another task, create a
dedicated task branch from the fetched `origin/main` in a separate worktree
beside the checkout. When reusing the current task worktree, fast-forward its
branch when possible. If it has diverged from `origin/main`, rebase unpublished
commits or merge `origin/main` into a published branch to preserve its history.
Preserve uncommitted changes. If they block the update, or if the update
conflicts, abort any merge or rebase started for the update and ask for
direction. Before starting work, confirm the task branch contains `origin/main`
with `git merge-base --is-ancestor origin/main HEAD`.

Reuse the same worktree across turns on the task. Keep review updates on the
published task branch and use a separate branch for a new task.

## Pull requests

Commit the reviewed changes and run the [verification checks](docs/contributing/verification.md).
When authorized to publish, push only the task branch to `darklang/compiler`
and open a pull request targeting `main` as ready for review. Maintainers merge
through GitHub after review and required CI checks pass. Keep the task branch
available for review and add follow-up commits for corrections.
Use the [PR template](.github/PULL_REQUEST_TEMPLATE.md) for the description.

In the completion report, give the outcome, commit, pull request or local
worktree, exact validation commands, and any failing or pending checks. Report
benchmark results against the task parent when applicable.
