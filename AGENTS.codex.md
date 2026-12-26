# Dark Compiler — Codex instructions

Follow the [shared repository rules](AGENTS.md) and the [pull request workflow](docs/contributing/workflow.md).

## Task worktrees

Check the worktree root and branch at the start of the task. Use a dedicated task
branch based on the current local `origin/main`, in a separate worktree beside
the checkout if the current worktree is on `main` or belongs to another task.
Refresh an eligible unpublished task branch from the local `origin/main` before
starting new work. Preserve uncommitted changes and stop if a refresh conflicts.
Reuse the same worktree across turns on the task. Keep review updates on the
same branch once it has been published, and start separate work on a new branch.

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
