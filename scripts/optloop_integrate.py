"""Review frozen discovery revisions and serialize verified compiler integration PRs."""

import contextlib
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import tempfile

import optloop as loop
import optloop_review as review


def ordinary_info(number):
    fields = ("state,baseRefName,headRefName,headRefOid,title,url,isDraft,reviewDecision,"
              "mergeStateStatus,statusCheckRollup,author")
    return json.loads(loop.output("gh", "pr", "view", str(number), "--repo", loop.REPO, "--json", fields))


def enqueue(db, number):
    info = ordinary_info(number)
    if (info["state"] != "OPEN" or info["baseRefName"] != "main"
            or info["headRefName"].startswith("opt/")
            or db.execute("SELECT 1 FROM jobs WHERE pr=?", (info["url"],)).fetchone()):
        raise ValueError("Expected an open ordinary PR against main")
    db.execute("""INSERT INTO train(number,head,title,state,detail,queued)
        VALUES(?,?,?,'waiting','Checking approval',unixepoch())
        ON CONFLICT(number) DO UPDATE SET head=excluded.head,title=excluded.title,
        state=excluded.state,detail=excluded.detail,queued=excluded.queued""",
        (number, info["headRefOid"], loop.readable(info["title"])))
    loop.event(db, None, f"Queued #{number} at {info['headRefOid'][:9]} for maintainer review")


def approved_revision(reviews, head, author):
    # A dismissal or a subsequent request for changes cancels that reviewer's approval.
    latest = {}
    for entry in reviews:
        user = entry.get("user") or {}
        if (user.get("type") == "User" and user.get("login") and user["login"] != author
                and entry["author_association"] in ("MEMBER", "OWNER", "COLLABORATOR")
                and entry["state"] in ("APPROVED", "CHANGES_REQUESTED", "DISMISSED")):
            latest[user["login"]] = entry
    return (any(r["state"] == "APPROVED" and r["commit_id"] == head for r in latest.values())
            and not any(r["state"] == "CHANGES_REQUESTED" for r in latest.values()))


def ordinary_state(number, head):
    info = ordinary_info(number)
    if info["state"] != "OPEN":
        return info["state"].lower(), "Removed from queue"
    if info["headRefOid"] != head or info["baseRefName"] != "main":
        return "changed", "Revision changed · enqueue again"
    if info["isDraft"] or info["reviewDecision"] in ("CHANGES_REQUESTED", "REVIEW_REQUIRED"):
        return "waiting", "Needs review"
    pages = json.loads(loop.output("gh", "api", f"repos/{loop.REPO}/pulls/{number}/reviews",
                                  "--paginate", "--slurp"))
    reviews = [entry for page in pages for entry in page]
    if not approved_revision(reviews, head, info["author"]["login"]):
        return "waiting", "Needs approval on this revision"
    if not review.ci_ready(info) or info["mergeStateStatus"] != "CLEAN":
        return "waiting", "Check CI or merge conflicts"
    return "ready", "Awaiting maintainer merge"


def refresh_train(db):
    """Read-only GitHub access. An ordinary PR is never copied into a compiler batch."""
    rows = db.execute("SELECT * FROM train WHERE state IN ('waiting','ready') ORDER BY queued,number")
    for row in rows.fetchall():
        number = row["number"]
        try:
            state, detail = ordinary_state(number, row["head"])
        except (KeyError, ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
            state, detail = "waiting", f"Could not verify approval: {exc}"
        updated = db.execute("UPDATE train SET state=?,detail=? WHERE number=? AND head=?",
                             (state, detail, number, row["head"]))
        if updated.rowcount and state != row["state"]:
            loop.event(db, None, f"PR #{number} · {state} · {detail}", state == "ready")


def ordinary_slot(db):
    return db.execute("SELECT * FROM train WHERE state='ready' ORDER BY queued,number LIMIT 1").fetchone()


def pr_info(url):
    return json.loads(loop.output("gh", "pr", "view", url, "--json",
        "state,isDraft,reviewDecision,statusCheckRollup,headRefOid,baseRefName,headRefName,body,title"))


def evidence_id(info):
    return hashlib.sha256(info["body"].encode()).hexdigest()


def assessment(db, key, head):
    return db.execute("SELECT * FROM assessments WHERE job=? AND head=?", (key, head)).fetchone()


def decide(db, key, head, decision, reason, evidence):
    with loop.transaction(db):
        row = loop.job(db, key)
        if row["state"] != "review" or loop.result(db, key)["head"] != head:
            raise ValueError("Candidate changed during review")
        db.execute("INSERT OR REPLACE INTO assessments VALUES(?,?,?,?,?)",
                   (key, head, decision, loop.readable(reason), evidence))
    loop.event(db, key, f"{row['name']} · {decision} · {head[:9]} {reason}")


def checked_inputs(db, row, head, info):
    base = row["base"]
    if (info["headRefOid"] != head or info["headRefName"] != row["branch"]
            or info["baseRefName"] != "main" or loop.git("rev-parse", head + "^{tree}") != row["verified"]
            or loop.result(db, row["id"])["base"] != base):
        raise ValueError("Unverified revision or base")
    loop.check_diff(base, head)
    paths = loop.git("diff", "--no-renames", "--name-only", base, head).splitlines()
    if any(p.startswith("src/backend/x64/") for p in paths) and not loop.local_discovery(db, row, head):
        if not any(c.get("context", c.get("name")) == "ci/circleci: test-x64"
                   and (c.get("state") or c.get("conclusion")) == "SUCCESS"
                   for c in info["statusCheckRollup"]):
            raise ValueError("Native x64 CI required")
    dark = loop.main_snapshot(db, base)
    candidate = loop.candidate_snapshot(db, base, head)
    if dark["track"] != candidate["track"] or dark["contract_sha256"] != candidate["contract_sha256"]:
        raise ValueError("Incompatible workload contract")
    return paths, review.performance(loop.counts(dark), loop.counts(candidate), row["name"])


def evaluate(db, directory, row, head, info):
    if not review.ci_ready(info, local_discovery=loop.local_discovery(db, row, head)):
        return
    try:
        paths, outcome = checked_inputs(db, row, head, info)
    except ValueError as exc:
        outcome = "human", str(exc)
    if not outcome:
        risk = review.risk(paths)
        if risk:
            outcome = "human", risk
        else:
            patch = loop.git("diff", "--no-ext-diff", row["base"], head, "--", "src", "test")
            if len(patch) > 80000:
                outcome = "human", "Patch exceeds independent review size limit"
            else:
                loop.event(db, row["id"], f"{row['name']} · reviewing · {head[:9]}")
                outcome = review.independent_review(head, info["body"], patch, directory / "reviews")
    decide(db, row["id"], head, *outcome, evidence_id(info))


def manual(db, key, head, decision, reason):
    row = loop.job(db, key)
    info = pr_info(row["pr"])
    if not reason.strip() or info["headRefOid"] != head or info["state"] != "OPEN":
        raise ValueError("Give the exact open PR head and a reason")
    if decision == "approved":
        if not review.ci_ready(info, local_discovery=loop.local_discovery(db, row, head)):
            raise ValueError("CI and review checks must pass")
        _, outcome = checked_inputs(db, row, head, info)
        if outcome and outcome[0] == "rejected":
            raise ValueError(outcome[1])
    decide(db, key, head, decision, "Maintainer: " + reason, evidence_id(info))


def candidates(db):
    return db.execute("""SELECT jobs.*,results.head,assessments.decision,assessments.reason,
        assessments.evidence FROM jobs JOIN results ON results.job=jobs.id
        LEFT JOIN assessments ON assessments.job=jobs.id AND assessments.head=results.head
        WHERE jobs.state='review' ORDER BY jobs.id""").fetchall()


def ready(db, row):
    info = pr_info(row["pr"])
    if (not review.ci_ready(info, local_discovery=loop.local_discovery(db, row, row["head"]))
            or evidence_id(info) != row["evidence"]
            or info["headRefOid"] != row["head"]):
        return False
    _, outcome = checked_inputs(db, row, row["head"], info)
    decision = assessment(db, row["id"], row["head"])
    return (decision and decision["decision"] == "approved" and decision["evidence"] == row["evidence"]
            and loop.job(db, row["id"])["state"] == "review"
            and (not outcome or (outcome[0] == "human" and decision["reason"].startswith("Maintainer: "))))


def create_batch(db, rows, base, state="queued"):
    with loop.transaction(db):
        key = db.execute("INSERT INTO batches(state,base,detail,size) VALUES(?,?,?,?)",
                         (state, base, "Waiting for integration", len(rows))).lastrowid
        db.executemany("INSERT INTO members VALUES(?,?,?)",
                       [(key, r["id"], r["head"]) for r in rows])
    return db.execute("SELECT * FROM batches WHERE id=?", (key,)).fetchone()


def batch_rows(db, batch):
    members = {(r["job"], r["head"]) for r in db.execute("SELECT * FROM members WHERE batch=?", (batch["id"],))}
    return [r for r in candidates(db) if (r["id"], r["head"]) in members and r["decision"] == "approved"]


def stage(db, batch, state, detail):
    db.execute("UPDATE batches SET state=?,detail=? WHERE id=?", (state, detail, batch["id"]))
    loop.event(db, None, f"Batch {batch['id']} · {state} · {detail}", state in ("held", "merged", "split"))


def split(db, batch, rows, reason):
    if batch["pr"]:
        stage(db, batch, "held", reason)
        return
    if len(rows) == 1:
        row = rows[0]
        decide(db, row["id"], row["head"], "human", "Integration failed: " + reason, row["evidence"])
        stage(db, batch, "failed", reason)
        return
    mid = len(rows) // 2
    with loop.transaction(db):
        db.execute("UPDATE batches SET state='split',detail=? WHERE id=?", (reason, batch["id"]))
        for group in (rows[:mid], rows[mid:]):
            key = db.execute("INSERT INTO batches(state,base,detail,size) VALUES('queued',?,?,?)",
                             (batch["base"], f"Isolating batch {batch['id']}", len(group))).lastrowid
            db.executemany("INSERT INTO members VALUES(?,?,?)", [(key, r["id"], r["head"]) for r in group])
    loop.event(db, None, f"Batch {batch['id']} split for isolation: {reason}", True)


def commit(message, *, amend=False):
    loop.git("-c", "user.name=Codex", "-c", "user.email=codex@users.noreply.github.com",
             "commit", *(["--amend"] if amend else []), "-m", message)


def apply_candidate(row):
    # Apply only the reviewed compiler and test delta. Never merge measurement files.
    patch = subprocess.check_output(["git", "diff", "--binary", "--no-ext-diff", "--no-renames",
                                     row["base"], row["head"], "--", "src", "test"])
    result = subprocess.run(["git", "apply", "--index", "-"], input=patch, capture_output=True)
    if result.returncode:
        raise ValueError(result.stderr.decode(errors="replace")[:300])
    commit(f"Integrate {row['name']} from {row['pr']}\n\nDiscovery revision {row['head']}")


def measure_main(db, base, logs, status):
    # A merge may have changed the compiler without updating the recorded baseline.
    loop.run_gates(base, logs, status, intermediate=True)
    if base != loop.git("rev-parse", "HEAD") or loop.git("status", "--porcelain"):
        raise ValueError("Main changed during baseline measurement")
    measured = loop.measurements(base, base, logs / "4.log")
    loop.refresh(db, base, measured)
    return measured


def combined_summary(base, before, head, rows):
    after = loop.snapshot(head, loop.DARK)
    original, measured = loop.counts(before), loop.counts(after)
    if before["track"] != after["track"] or before["contract_sha256"] != after["contract_sha256"]:
        raise ValueError("Workload contract changed")
    for row in rows:
        outcome = review.performance(original, measured, row["name"])
        if outcome and outcome[0] == "rejected":
            raise ValueError(f"{row['name']}: {outcome[1]}")
    scores = loop.comparisons(base, before, loop.snapshot(base, loop.RUST))
    old = loop.geometric_means(scores)
    new = loop.geometric_means([(n, measured[n], a, b) for n, _, a, b in scores])
    means = "   ".join(f"{lang} {loop.multiple(a)} → {loop.multiple(b)}"
                       for lang, a, b in zip(("Rust", "Roc"), old, new))
    return means


def record_step(db, batch, row, logs, progress, final, base):
    """Measure the cumulative compiler before applying the next source delta."""
    parent = loop.git("rev-parse", "HEAD^")
    source = loop.git("rev-parse", "HEAD")
    loop.run_gates(base if final else parent, logs, progress, record=True, intermediate=not final)
    if source != loop.git("rev-parse", "HEAD"):
        raise ValueError("Source revision changed")
    changes = set(loop.git("diff", "--name-only", "HEAD").splitlines())
    if loop.DARK not in changes or not changes <= loop.REPORTS | {loop.DARK}:
        raise ValueError("Unexpected recording changes")
    measured = loop.counts(loop.measurements(parent, source, logs / "4.log"))
    baseline = loop.main_snapshot(db, parent)
    before = loop.counts(baseline)
    name = row["name"]
    outcome = review.performance(before, measured, name)
    if outcome and outcome[0] == "rejected":
        raise ValueError(f"{name}: {outcome[1]}")
    snapshot = json.loads(Path(loop.DARK).read_text())
    if measured != loop.counts(snapshot) or snapshot["compiler"]["commit"] != source:
        raise ValueError("Verification and recording disagree")
    # Keep the original measured source object locally. The recorder embeds its SHA,
    # so the final commit containing those files necessarily has a different SHA.
    loop.git("update-ref", f"refs/optloop/measured/{source}", source)
    loop.git("add", "--", *sorted(changes))
    title = loop.result(db, row["id"])["title"].removeprefix("[skip ci] ").strip()
    if "[skip ci]" in title.lower() or "[ci skip]" in title.lower():
        title = f"Optimize {name}"
    delta = f"{before[name]:,} → {measured[name]:,} ({measured[name]/before[name]-1:+.2%})"
    commit(f"{title}\n\n{name}: {delta}\nDiscovery: {row['pr']} at {row['head']}\nMeasured-Revision: {source}",
           amend=True)
    head = loop.git("rev-parse", "HEAD")
    means = combined_summary(parent, baseline, head, [row])
    db.execute("INSERT OR REPLACE INTO batch_steps VALUES(?,?,?,?)",
               (batch["id"], row["id"], head, f"{delta}   {means}"))
    table = ["| Workload | Before | After | Change |", "|---|---:|---:|---:|"]
    for workload, old in sorted(before.items()):
        new = measured[workload]
        if new != old:
            table.append(f"| {workload} | {old:,} | {new:,} | {new/old-1:+.2%} |")
    return (f"### {name} · `{head[:9]}`\n\n{row['pr']} · {delta}\n\n{means}\n\n"
            "<details><summary>All improvements from this step</summary>\n\n"
            + "\n".join(table) + "\n\n</details>")


def batch_description(base, head, rows, summary, results):
    commits = loop.git("log", "--reverse", "--format=- %h %s", base + ".." + head)
    checks = "\n".join(f"- ✅ `{shlex.join(cmd)}`" for cmd in loop.gates(base, True))
    return f"""## Problem

The discovery measurements do not account for interactions between compiler changes.

## Solution

**Use Create a merge commit.** Keep each optimization and its generated reports together in history.
Each step compares against the preceding commit. The first step uses a fresh full measurement
of main before any patches, so earlier unrecorded changes on main are excluded.

{results}

## Implementation details

Each commit links the discovery revision and records the exact pre-amend compiler SHA.
The snapshot names that measured revision. The published commit adds its generated files.
The original discovery PRs are superseded on merge.

## Committed

{commits}

## Verification

{checks}
- ✅ Each intermediate step also runs `./build --ai`, `./benchmarks/run_benchmarks.sh --verify-parent --parent HEAD^ full`, `./benchmarks/run_benchmarks.sh full` and `./benchmarks/bench report` before the next change.
- ⏳ Required CircleCI checks and maintainer approval pending.

## Benchmarks

{loop.TRACK} against `{base}`. Full-profile geometric means of Dark/reference instructions, lower is better.

{summary}

All workloads were equal or improved. The suite means in this section compare the whole batch to its parent.
CircleCI comparison pending.
"""


def active(db):
    return loop.control(db)["mode"] == "running"


def publish_batch(db, batch, base, rows, logs, summary, results):
    key = batch["id"]
    head = loop.git("rev-parse", "HEAD")
    if loop.git("status", "--porcelain"):
        raise ValueError("Unexpected files after verification")
    loop.check_diff(base, head)
    body = logs / "pr.md"
    body.write_text(batch_description(base, head, rows, summary, results))
    if not all(ready(db, r) for r in rows):
        raise ValueError("One of the pinned PRs is no longer eligible")
    if not batch["pr"] and ordinary_slot(db):
        stage(db, batch, "queued", "Waiting for ordinary PR")
        return
    if not active(db) or loop.fetch() != base:
        stage(db, batch, "queued", "Paused or main advanced during verification")
        return
    branch = f"opt/integration-{key}"
    ref = f"refs/heads/{branch}"
    expected = batch["head"] or ""
    if batch["pr"]:
        info = pr_info(batch["pr"])
        if info["headRefOid"] != expected or info["state"] != "OPEN" or info["headRefName"] != branch:
            raise ValueError("Integration PR changed during verification")
    loop.git("push", f"--force-with-lease={ref}:{expected}", "origin", f"{head}:{ref}")
    title = f"Integrate optimization batch {key} ({', '.join(r['name'] for r in rows)})"
    if batch["pr"]:
        url = batch["pr"]
        loop.output("gh", "pr", "edit", url, "--body-file", body)
    else:
        url = loop.output("gh", "pr", "create", "--repo", loop.REPO, "--head", branch,
                          "--base", "main", "--title", title, "--body-file", body)
    db.execute("""UPDATE batches SET pr=?,head=?,base=?,summary=?,state='published',
                  detail='Waiting for CircleCI and review' WHERE id=?""", (url, head, base, summary, key))
    loop.event(db, None, f"Batch {key} published · {url} · {summary}", True)


def integrate(db, directory, batch):
    rows = batch_rows(db, batch)
    if len(rows) != batch["size"] or not all(ready(db, r) for r in rows):
        stage(db, batch, "held" if batch["pr"] else "cancelled", "Candidate or CI changed")
        return
    with loop.slot(directory, full=True):
        if not active(db) or (not batch["pr"] and ordinary_slot(db)):
            return
        base = loop.fetch()
        key = batch["id"]
        if batch["pr"]:
            # Never refresh a stale lease or overwrite a collaborator's update.
            loop.git("fetch", "origin", f"refs/heads/opt/integration-{key}")
            if loop.git("rev-parse", "FETCH_HEAD") != batch["head"]:
                raise ValueError("Integration branch changed. Inspect the new tip")
        stage(db, batch, "building", f"Applying to {base[:9]}")
        root = Path(tempfile.mkdtemp(prefix=f"opt-batch-{key}-", dir=Path.cwd().parent))
        logs = directory / "batches" / root.name
        logs.mkdir(parents=True)
        loop.git("worktree", "add", "--detach", str(root), base)
        try:
            with contextlib.chdir(root):
                def baseline_progress(cmd):
                    if not active(db):
                        raise InterruptedError("Paused")
                    db.execute("UPDATE batches SET base=?,detail=? WHERE id=?",
                               (base, f"Measuring main · {loop.readable(cmd)}", key))

                try:
                    baseline = measure_main(db, base, logs / "main", baseline_progress)
                except InterruptedError:
                    stage(db, batch, "queued", "Paused")
                    return
                steps = []
                db.execute("DELETE FROM batch_steps WHERE batch=?", (key,))
                try:
                    for index, row in enumerate(rows, 1):
                        def progress(cmd):
                            if not active(db):
                                raise InterruptedError("Paused")
                            detail = f"{index}/{len(rows)} · {row['name']} · {loop.readable(cmd)}"
                            db.execute("UPDATE batches SET detail=? WHERE id=?", (detail, key))

                        progress("Applying patch")
                        try:
                            apply_candidate(row)
                        except ValueError as exc:
                            decide(db, row["id"], row["head"], "human", "Patch conflict: " + str(exc), row["evidence"])
                            stage(db, batch, "held" if batch["pr"] else "cancelled", str(exc))
                            return
                        steps.append(record_step(db, batch, row, logs / str(index), progress,
                                                 index == len(rows), base))
                    summary = combined_summary(base, baseline, "HEAD", rows)
                    stored = loop.counts(loop.snapshot(base, loop.DARK))
                    drift = sum(n != stored[k] for k, n in loop.counts(baseline).items())
                    if drift:
                        steps.insert(0, f"Main already differs from its stored snapshot on {drift} workloads. "
                                     "The first generated report also captures those existing changes.")
                    results = "\n\n".join(steps)
                except InterruptedError:
                    stage(db, batch, "queued", "Paused")
                    return
                except (subprocess.CalledProcessError, ValueError) as exc:
                    split(db, batch, rows, f"{exc} · {logs.name}")
                    return
                publish_batch(db, batch, base, rows, logs, summary, results)
        finally:
            # Remove only this disposable checkout. Preserve unexpected edits for inspection.
            if not loop.git("-C", str(root), "status", "--porcelain"):
                loop.git("worktree", "remove", str(root))


def refresh_batch(db, batch):
    info = pr_info(batch["pr"])
    if info["headRefOid"] != batch["head"]:
        stage(db, batch, "held", "Published head changed outside the controller")
    elif info["state"] == "MERGED":
        with loop.transaction(db):
            landed = db.execute("""SELECT jobs.id FROM members JOIN jobs ON jobs.id=members.job
                JOIN results ON results.job=jobs.id AND results.head=members.head
                WHERE members.batch=? AND jobs.state IN ('review','closed')""", (batch["id"],))
            for row in landed.fetchall():
                db.execute("UPDATE jobs SET state='integrated',phase='landed' WHERE id=?", (row["id"],))
                db.execute("UPDATE publications SET closed=unixepoch(),outcome='merged' WHERE job=?", (row["id"],))
            db.execute("UPDATE batches SET state='merged',detail='Landed' WHERE id=?", (batch["id"],))
        loop.event(db, None, f"Batch {batch['id']} landed · {batch['summary']}", True)
    elif info["state"] != "OPEN":
        for row in batch_rows(db, batch):
            decide(db, row["id"], row["head"], "human", "Integration PR closed without merging", row["evidence"])
        stage(db, batch, "closed", "Closed without merging")
    elif info["reviewDecision"] == "CHANGES_REQUESTED" or info["isDraft"]:
        stage(db, batch, "held", "Maintainer action required")
    elif batch["base"] != loop.control(db)["base"]:
        stage(db, batch, "queued", "Refresh integration branch only")
    else:
        detail = "CI passed · awaiting maintainer" if review.ci_ready(info) else "Check CI"
        db.execute("UPDATE batches SET detail=? WHERE id=?", (detail, batch["id"]))


def process(db, directory):
    """Controller child. Serialize admission and batch publication across restarts."""
    with loop.lock(directory / "integration.lock"):
        if not active(db):
            return
        current = db.execute("SELECT * FROM batches WHERE state IN ('published','building','held')").fetchone()
        if current and current["state"] == "published":
            try:
                refresh_batch(db, current)
            except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as exc:
                loop.event(db, None, f"Could not refresh integration PR: {exc}")
        elif current and current["state"] == "building":
            stage(db, current, "held", "Interrupted build. Inspect retained checkout before retry")
        reviewed = 0
        for row in candidates(db):
            if not active(db):
                return
            if row["decision"] or row["checks"] != "verified":
                continue
            try:
                evaluate(db, directory, row, row["head"], pr_info(row["pr"]))
                reviewed += 1
            except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as exc:
                loop.event(db, row["id"], f"Review unavailable: {exc}")
        if reviewed:
            queue = candidates(db)
            totals = [sum(r["decision"] == value for r in queue)
                      for value in ("approved", "human", "rejected")]
            loop.event(db, None, f"Queue · {totals[0]} approved · {totals[1]} need review · {totals[2]} rejected", True)
        if current or not active(db):
            return
        batch = db.execute("SELECT * FROM batches WHERE state='queued' ORDER BY id LIMIT 1").fetchone()
        if ordinary_slot(db) and not (batch and batch["pr"]):
            return
        if not batch:
            eligible = [r for r in candidates(db) if r["decision"] == "approved" and r["checks"] == "verified"]
            if not eligible:
                return
            batch = create_batch(db, eligible[:5], loop.control(db)["base"])
        try:
            integrate(db, directory, batch)
        except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as exc:
            stage(db, batch, "held", str(exc))
