"""Review frozen discovery revisions and serialize verified compiler integration PRs."""

import contextlib
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import tempfile

import optloop as loop
import optloop_suite as suite
import optloop_review as review


def ordinary_info(selector):
    fields = ("number,state,baseRefName,headRefName,headRefOid,title,url,isDraft,reviewDecision,"
              "statusCheckRollup")
    return json.loads(loop.output("gh", "pr", "view", str(selector), "--repo", loop.REPO, "--json", fields))


def enqueue(db, number=None):
    """The operator's explicit instruction approves this exact published revision."""
    if number is None:
        branch = loop.git("branch", "--show-current")
        if not branch or branch == "main" or loop.git("status", "--porcelain"):
            raise ValueError("Enqueue from a clean task branch with an open PR")
        info = ordinary_info(branch)
        if info["headRefName"] != branch or info["headRefOid"] != loop.git("rev-parse", "HEAD"):
            raise ValueError("Local branch and published PR must match before approval")
        number = info["number"]
    else:
        info = ordinary_info(number)
    if (info["state"] != "OPEN" or info["baseRefName"] != "main"
            or info["headRefName"].startswith("opt/")
            or db.execute("SELECT 1 FROM jobs WHERE pr=?", (info["url"],)).fetchone()):
        raise ValueError("Expected an open ordinary PR against main")
    head = info["headRefOid"]
    # A reservation from the previous workflow never constitutes approval.
    db.execute("""INSERT INTO train(number,head,title,state,detail,queued)
        VALUES(?,?,?,'checking','Checking CI',unixepoch())
        ON CONFLICT(number) DO UPDATE SET head=excluded.head,title=excluded.title,
        state=excluded.state,detail=excluded.detail,queued=excluded.queued
        WHERE train.head!=excluded.head OR train.state NOT IN ('checking','eligible')""",
        (number, head, loop.readable(info["title"])))
    message = f"Approved and queued #{number} at {head} for batch integration"
    if not review.ci_ready(info):
        message += " · waiting for CI or review checks"
    loop.event(db, None, message)
    return message


def ordinary_state(number, head):
    info = ordinary_info(number)
    if info["state"] != "OPEN":
        return info["state"].lower(), "Removed from queue"
    if info["headRefOid"] != head or info["baseRefName"] != "main":
        return "changed", "Revision changed · enqueue again"
    if info["isDraft"] or info["reviewDecision"] == "CHANGES_REQUESTED":
        return "checking", "Draft or changes requested"
    if not review.ci_ready(info):
        return "checking", "Waiting for CI"
    return "eligible", "Approved"


def refresh_train(db):
    rows = db.execute("SELECT * FROM train WHERE state IN ('checking','eligible')")
    for row in rows.fetchall():
        number = row["number"]
        try:
            state, detail = ordinary_state(number, row["head"])
        except (KeyError, ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
            state, detail = "checking", f"Could not verify revision: {exc}"
        updated = db.execute("""UPDATE train SET state=?,detail=?
            WHERE number=? AND head=? AND state=?""", (state, detail, number, row["head"], row["state"]))
        if updated.rowcount and state != row["state"]:
            loop.event(db, None, f"PR #{number} · {state} · {detail}", state == "changed")


def ordinary_candidates(db):
    return db.execute("""SELECT *, 'PR #' || number AS name, ? || number AS pr
        FROM train WHERE state='eligible' ORDER BY queued,number""", (f"https://github.com/{loop.REPO}/pull/",)).fetchall()


def ordinary(row):
    return "number" in row.keys()


def pr_info(url):
    return json.loads(loop.output("gh", "pr", "view", url, "--json",
        "state,isDraft,reviewDecision,statusCheckRollup,headRefOid,baseRefName,headRefName,body,title,"
        "number,url,baseRefOid,isCrossRepository,mergeStateStatus,mergeable,latestReviews"))


def evidence_id(info):
    return hashlib.sha256(info["body"].encode()).hexdigest()


def assessment(db, key, head):
    return db.execute("SELECT * FROM assessments WHERE job=? AND head=?", (key, head)).fetchone()


def decide(db, key, head, decision, reason, evidence, *, manual_review=False):
    with loop.transaction(db):
        row = loop.job(db, key)
        if row["name"] in suite.TARGETS and decision == "approved" and not manual_review:
            raise ValueError(suite.MANUAL)
        if row["state"] != "review" or loop.result(db, key)["head"] != head:
            raise ValueError("Candidate changed during review")
        db.execute("INSERT OR REPLACE INTO assessments VALUES(?,?,?,?,?)",
                   (key, head, decision, loop.readable(reason), evidence))
    label = "worker follow-up" if decision == "human" and review.worker_followup(reason) else decision
    loop.event(db, key, f"{row['name']} · {label} · {head[:9]} {reason}")


def checked_inputs(db, row, head, info):
    base = row["base"]
    if (info["headRefOid"] != head or info["headRefName"] != row["branch"]
            or info["baseRefName"] != "main" or loop.git("rev-parse", head + "^{tree}") != row["verified"]
            or loop.result(db, row["id"])["base"] != base):
        raise ValueError("Unverified revision or base")
    loop.check_diff(base, head, suite_work=row["name"] in suite.TARGETS)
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
    if row["name"] in suite.TARGETS:
        suite.evidence(db, base, head, row["name"])
    outcome = review.performance(loop.counts(dark), loop.counts(candidate), row["name"])
    if not outcome and row["name"] in suite.TARGETS:
        return paths, ("human", suite.MANUAL)
    return paths, outcome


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
    decide(db, key, head, decision, "Maintainer: " + reason, evidence_id(info), manual_review=True)


def candidates(db):
    return db.execute("""SELECT jobs.*,results.head,assessments.decision,assessments.reason,
        assessments.evidence FROM jobs JOIN results ON results.job=jobs.id
        LEFT JOIN assessments ON assessments.job=jobs.id AND assessments.head=results.head
        WHERE jobs.state='review' ORDER BY jobs.id""").fetchall()


def ready(db, row):
    if ordinary(row):
        return (db.execute("SELECT 1 FROM train WHERE number=? AND head=? AND state='eligible'",
                           (row["number"], row["head"])).fetchone() is not None
                and ordinary_state(row["number"], row["head"])[0] == "eligible")
    info = pr_info(row["pr"])
    if (not review.ci_ready(info, local_discovery=loop.local_discovery(db, row, row["head"]))
            or evidence_id(info) != row["evidence"]
            or info["headRefOid"] != row["head"]):
        return False
    _, outcome = checked_inputs(db, row, row["head"], info)
    decision = assessment(db, row["id"], row["head"])
    if row["name"] in suite.TARGETS and (not decision or not decision["reason"].startswith("Maintainer: ")):
        return False
    return (decision and decision["decision"] == "approved" and decision["evidence"] == row["evidence"]
            and loop.job(db, row["id"])["state"] == "review"
            and (not outcome or (outcome[0] == "human" and decision["reason"].startswith("Maintainer: "))))


def insert_batch(db, rows, base, state, detail):
    key = db.execute("INSERT INTO batches(state,base,detail,size) VALUES(?,?,?,?)",
                     (state, base, detail, len(rows))).lastrowid
    db.executemany("INSERT INTO batch_prs VALUES(?,?,?)",
                   [(key, r["number"], r["head"]) for r in rows if ordinary(r)])
    db.executemany("INSERT INTO members VALUES(?,?,?)",
                   [(key, r["id"], r["head"]) for r in rows if not ordinary(r)])
    return db.execute("SELECT * FROM batches WHERE id=?", (key,)).fetchone()


def create_batch(db, rows, base, state="queued"):
    with loop.transaction(db):
        return insert_batch(db, rows, base, state, "Waiting for integration")


def batch_rows(db, batch):
    prs = {(r["number"], r["head"]) for r in db.execute("SELECT * FROM batch_prs WHERE batch=?", (batch["id"],))}
    members = {(r["job"], r["head"]) for r in db.execute("SELECT * FROM members WHERE batch=?", (batch["id"],))}
    return ([r for r in ordinary_candidates(db) if (r["number"], r["head"]) in prs]
            + [r for r in candidates(db) if (r["id"], r["head"]) in members and r["decision"] == "approved"])


def block(db, row, reason):
    if ordinary(row):
        db.execute("UPDATE train SET state='blocked',detail=? WHERE number=? AND head=?",
                   (reason, row["number"], row["head"]))
    else:
        decide(db, row["id"], row["head"], "human", reason, row["evidence"])


def stage(db, batch, state, detail):
    db.execute("UPDATE batches SET state=?,detail=? WHERE id=?", (state, detail, batch["id"]))
    loop.event(db, None, f"Batch {batch['id']} · {state} · {detail}", state in ("held", "merged", "split"))


def split(db, batch, rows, reason):
    if batch["pr"]:
        stage(db, batch, "held", reason)
        return
    if len(rows) == 1:
        row = rows[0]
        block(db, row, "Integration failed: " + reason)
        stage(db, batch, "failed", reason)
        return
    mid = len(rows) // 2
    with loop.transaction(db):
        db.execute("UPDATE batches SET state='split',detail=? WHERE id=?", (reason, batch["id"]))
        for group in (rows[:mid], rows[mid:]):
            insert_batch(db, group, batch["base"], "queued", f"Isolating batch {batch['id']}")
    loop.event(db, None, f"Batch {batch['id']} split for isolation: {reason}", True)


def commit(message, *, amend=False):
    loop.git("-c", "user.name=Codex", "-c", "user.email=codex@users.noreply.github.com",
             "commit", *(["--amend"] if amend else []), "-m", message)


def merge_ordinary(row):
    """Keep the original PR commits reachable through the exact approved second parent."""
    head = row["head"]
    loop.git("fetch", "--no-tags", "origin", f"refs/pull/{row['number']}/head")
    if loop.git("rev-parse", "FETCH_HEAD") != head:
        raise ValueError(f"{row['name']} changed · enqueue again")
    try:
        loop.git("-c", "user.name=Codex", "-c", "user.email=codex@users.noreply.github.com",
                 "merge", "--no-ff", "--no-commit", head)
    except RuntimeError as exc:
        conflicts = set(loop.git("diff", "--diff-filter=U", "--name-only", "-z").strip("\0").split("\0"))
        if not conflicts <= loop.REPORTS | {loop.DARK}:
            raise ValueError(f"{row['name']} needs conflict resolution on the original PR") from exc
        # The previous complete snapshot is the baseline for a new full recording.
        if loop.DARK in conflicts:
            loop.git("restore", "--source=HEAD", "--staged", "--worktree", "--", loop.DARK)
        subprocess.run(["./benchmarks/bench", "report"], check=True, capture_output=True)
        loop.git("add", "--", *sorted(conflicts))
    if loop.git("rev-parse", "MERGE_HEAD") != head:
        raise ValueError("Unexpected merge parent")
    commit(f"Merge {row['name']} for integration\n\nApproved revision {head}")


def apply_candidate(row):
    if ordinary(row):
        return merge_ordinary(row)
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
        if ordinary(row):
            continue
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
    name = row["name"]
    compiler = name in suite.TARGETS
    loop.run_gates(base if final else parent, logs, progress, record=True,
                   intermediate=not final, profile=compiler)
    if source != loop.git("rev-parse", "HEAD"):
        raise ValueError("Source revision changed")
    changes = set(loop.git("diff", "--name-only", "HEAD").splitlines())
    if not changes <= loop.REPORTS | {loop.DARK}:
        raise ValueError("Unexpected recording changes")
    measured = loop.counts(loop.measurements(parent, source, logs / "4.log"))
    baseline = loop.main_snapshot(db, parent)
    before = loop.counts(baseline)
    if ordinary(row):
        if before.keys() != measured.keys() or any(measured[k] > n for k, n in before.items()):
            raise ValueError(f"{name} changed the workload set or regressed a benchmark")
    else:
        outcome = review.performance(before, measured, name)
        if outcome and outcome[0] == "rejected":
            raise ValueError(f"{name}: {outcome[1]}")
    snapshot = json.loads(Path(loop.DARK).read_text())
    if (measured != loop.counts(snapshot)
            or (loop.DARK in changes and snapshot["compiler"]["commit"] != source)
            or (not ordinary(row) and not compiler and loop.DARK not in changes)):
        raise ValueError("Verification and recording disagree")
    if compiler:
        samples = loop.compare_suite(parent, logs, progress)
    # Keep the original measured source object locally. The recorder embeds its SHA,
    # so the final commit containing those files necessarily has a different SHA.
    loop.git("update-ref", f"refs/optloop/measured/{source}", source)
    if changes:
        loop.git("add", "--", *sorted(changes))
    if ordinary(row):
        title = f"Merge {name} · {row['title']}"
        delta = "Unchanged instructions" if before == measured else "Improved instructions"
        origin = "Approved PR"
    else:
        title = loop.result(db, row["id"])["title"].removeprefix("[skip ci] ").strip()
        delta = (suite.summary(*suite.times(samples)) if compiler else
                 f"{before[name]:,} → {measured[name]:,} ({measured[name]/before[name]-1:+.2%})")
        origin = "Discovery"
    if "[skip ci]" in title.lower() or "[ci skip]" in title.lower():
        title = f"Integrate {name}"
    commit(f"{title}\n\n{name}: {delta}\n{origin}: {row['pr']} at {row['head']}\nMeasured-Revision: {source}",
           amend=True)
    head = loop.git("rev-parse", "HEAD")
    means = combined_summary(parent, baseline, head, [row])
    if ordinary(row):
        if loop.git("rev-parse", "HEAD^2") != row["head"]:
            raise ValueError("Integration lost its approved merge parent")
    else:
        db.execute("INSERT OR REPLACE INTO batch_steps VALUES(?,?,?,?)",
                   (batch["id"], row["id"], head, f"{delta}   {means}"))
    heading = f"### {name} · `{head[:9]}`\n\n{row['pr']} · {delta}\n\n{means}"
    if compiler:
        heading += "\n\nFull host test suite against the preceding commit\n\n" + suite.report(samples)
    if before == measured:
        return heading
    table = ["| Workload | Before | After | Change |", "|---|---:|---:|---:|"]
    for workload, old in sorted(before.items()):
        new = measured[workload]
        if new != old:
            table.append(f"| {workload} | {old:,} | {new:,} | {new/old-1:+.2%} |")
    return (heading + "\n\n<details><summary>All improvements from this step</summary>\n\n"
            + "\n".join(table) + "\n\n</details>")


def batch_description(base, head, rows, summary, results):
    commits = loop.git("log", "--reverse", "--first-parent", "--format=- %h %s", base + ".." + head)
    checks = "\n".join(f"- ✅ `{shlex.join(cmd)}`" for cmd in loop.gates(base, True))
    return f"""## Problem

Individual PR checks do not cover interactions between the queued changes.

## Solution

**Automatic merge commit after checks pass.** Optloop rechecks the approved revisions and
current main before merging. Each optimization stays with its generated reports in history.
Each step compares against the preceding commit. The first step uses a fresh full measurement
of main before any patches, so earlier unrecorded changes on main are excluded.

{results}

## Implementation details

Ordinary PRs retain their approved commits through a merge commit. Each optimization
has its own commit. Measured-Revision identifies the source before attaching reports.
Equal measurements retain the existing snapshot.
The original discovery PRs are superseded on merge.

## Committed

{commits}

## Verification

{checks}
- ✅ Each intermediate step also runs `./build --ai`, `./benchmarks/run_benchmarks.sh --verify-parent --parent HEAD^ full`, `./benchmarks/run_benchmarks.sh full` and `./benchmarks/bench report` before the next change.
- ⏳ Waiting for required checks before automatic merge.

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
    if not any(ordinary(r) for r in rows):
        loop.check_diff(base, head, suite_work=any(r["name"] in suite.TARGETS for r in rows))
    body = logs / "pr.md"
    body.write_text(batch_description(base, head, rows, summary, results))
    if not all(ready(db, r) for r in rows):
        stage(db, batch, "held" if batch["pr"] else "cancelled", "PR or approval changed before publication")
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
    title = f"Integrate batch {key} ({', '.join(r['name'] for r in rows)})"
    if batch["pr"]:
        url = batch["pr"]
        loop.output("gh", "pr", "edit", url, "--body-file", body)
    else:
        url = loop.output("gh", "pr", "create", "--repo", loop.REPO, "--head", branch,
                          "--base", "main", "--title", title, "--body-file", body)
    db.execute("""UPDATE batches SET pr=?,head=?,base=?,summary=?,state='published',
                  detail='Waiting for CI · automatic merge' WHERE id=?""", (url, head, base, summary, key))
    loop.event(db, None, f"Batch {key} published · {url} · {summary}", True)


def integrate(db, directory, batch):
    rows = batch_rows(db, batch)
    if len(rows) != batch["size"] or not all(ready(db, r) for r in rows):
        stage(db, batch, "held" if batch["pr"] else "cancelled", "Candidate or CI changed")
        return
    with loop.slot(directory, full=True):
        if not active(db):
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
                        if ordinary(row) and not ready(db, row):
                            stage(db, batch, "held" if batch["pr"] else "cancelled", "PR or approval changed")
                            return
                        try:
                            apply_candidate(row)
                            if not ordinary(row):
                                loop.check_diff("HEAD^", suite_work=row["name"] in suite.TARGETS)
                        except ValueError as exc:
                            block(db, row, "Patch conflict: " + str(exc))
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


def landed(db, batch):
    with loop.transaction(db):
        landed = db.execute("""SELECT jobs.id FROM members JOIN jobs ON jobs.id=members.job
            JOIN results ON results.job=jobs.id AND results.head=members.head
            WHERE members.batch=? AND jobs.state IN ('review','closed')""", (batch["id"],))
        for row in landed.fetchall():
            db.execute("UPDATE jobs SET state='integrated',phase='landed' WHERE id=?", (row["id"],))
            db.execute("UPDATE publications SET closed=unixepoch(),outcome='merged' WHERE job=?", (row["id"],))
        db.execute("""UPDATE train SET state='integrated',detail='Landed' WHERE (number,head) IN
            (SELECT number,head FROM batch_prs WHERE batch=?)""", (batch["id"],))
        db.execute("UPDATE batches SET state='merged',detail='Landed' WHERE id=?", (batch["id"],))
    loop.event(db, None, f"Batch {batch['id']} landed · {batch['summary']}", True)


def mergeable(info):
    return (info["mergeable"] == "MERGEABLE" and info["mergeStateStatus"] == "CLEAN"
            and info["reviewDecision"] in ("", None, "APPROVED")
            and not any(r["state"] == "CHANGES_REQUESTED" for r in info["latestReviews"])
            and review.ci_ready(info))


def integration_identity(batch, info):
    return (info["url"] == batch["pr"] == f"https://github.com/{loop.REPO}/pull/{info['number']}"
            and not info["isCrossRepository"] and info["baseRefName"] == "main"
            and info["headRefName"] == f"opt/integration-{batch['id']}"
            and info["headRefOid"] == batch["head"])


def merge_batch(db, batch):
    """Only controller-published, fully verified batches may enter main."""
    rows = batch_rows(db, batch)
    if not rows or len(rows) != batch["size"] or not all(ready(db, r) for r in rows):
        stage(db, batch, "held", "Source revision, approval or checks changed")
        return
    # Refresh the PR after the slower source checks. GitHub enforces the head
    # again on the merge request. Never enable deferred merging or bypass rules.
    info = pr_info(batch["pr"])
    if info["state"] != "OPEN" or not integration_identity(batch, info):
        return  # Reconcile a concurrent close, merge or edit on the next poll.
    if info["baseRefOid"] != batch["base"] or loop.fetch() != batch["base"]:
        stage(db, batch, "queued", "Refresh integration branch only")
        return
    if not active(db) or not mergeable(info) or batch_rows(db, batch) != rows:
        return
    reply = json.loads(loop.output("gh", "api", "--method", "PUT",
        f"repos/{loop.REPO}/pulls/{info['number']}/merge", "-f", "merge_method=merge",
        "-f", f"sha={batch['head']}"))
    if reply.get("merged") is True:
        landed(db, batch)
        loop.refresh(db, loop.fetch())
    else:
        stage(db, batch, "held", "GitHub declined merge · " + reply.get("message", "Inspect PR"))


def refresh_batch(db, batch):
    info = pr_info(batch["pr"])
    if info["headRefOid"] != batch["head"]:
        stage(db, batch, "held", "Published head changed outside the controller")
    elif info["state"] == "MERGED":
        landed(db, batch)
    elif info["state"] != "OPEN":
        for row in batch_rows(db, batch):
            block(db, row, "Integration PR closed without merging")
        stage(db, batch, "closed", "Closed without merging")
    elif batch["state"] == "held":
        return  # Keep the hold until an explicit retry or the PR closes.
    elif db.execute("""SELECT 1 FROM batch_prs p LEFT JOIN train t
            ON p.number=t.number AND p.head=t.head WHERE p.batch=?
            AND (t.number IS NULL OR t.state NOT IN ('checking','eligible'))""", (batch["id"],)).fetchone():
        stage(db, batch, "held", "Ordinary PR changed or withdrawn · do not merge")
    elif info["reviewDecision"] == "CHANGES_REQUESTED" or info["isDraft"]:
        stage(db, batch, "held", "Maintainer action required")
    elif db.execute("""SELECT 1 FROM batch_prs p JOIN train t ON p.number=t.number AND p.head=t.head
            WHERE p.batch=? AND t.state='checking'""", (batch["id"],)).fetchone():
        db.execute("UPDATE batches SET detail='Source checks pending · do not merge' WHERE id=?", (batch["id"],))
    elif batch["base"] != loop.control(db)["base"]:
        stage(db, batch, "queued", "Refresh integration branch only")
    elif not integration_identity(batch, info):
        stage(db, batch, "held", "Integration PR repository or branch changed")
    elif info["baseRefOid"] != batch["base"]:
        stage(db, batch, "queued", "Refresh integration branch only")
    elif active(db) and batch["state"] == "published" and mergeable(info):
        merge_batch(db, batch)
    else:
        detail = "Waiting for GitHub checks or review" if review.ci_ready(info) else "Check CI"
        db.execute("UPDATE batches SET detail=? WHERE id=?", (detail, batch["id"]))


def process(db, directory):
    """Controller child. Serialize admission and batch publication across restarts."""
    with loop.lock(directory / "integration.lock"):
        if not active(db):
            return
        current = db.execute("SELECT * FROM batches WHERE state IN ('published','building','held')").fetchone()
        if current and current["pr"] and current["state"] in ("published", "held"):
            try:
                refresh_batch(db, current)
            except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as exc:
                detail = f"Integration check or merge failed · {exc}"
                if current["state"] == "published" and current["detail"] != detail:
                    db.execute("UPDATE batches SET detail=? WHERE id=? AND state='published'", (detail, current["id"]))
                    loop.event(db, None, detail, True)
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
            followups = sum(r["decision"] == "human" and review.worker_followup(r["reason"]) for r in queue)
            loop.event(db, None, f"Queue · {totals[0]} approved · {totals[1]-followups} need review"
                       f" · {followups} worker follow-ups · {totals[2]} rejected", True)
        if not active(db) or (current and db.execute(
                "SELECT state FROM batches WHERE id=?", (current["id"],)).fetchone()[0] != "merged"):
            return
        batch = db.execute("SELECT * FROM batches WHERE state='queued' ORDER BY id LIMIT 1").fetchone()
        if not batch:
            eligible = ordinary_candidates(db) + [
                r for r in candidates(db) if r["decision"] == "approved" and r["checks"] == "verified"]
            if not eligible:
                return
            batch = create_batch(db, eligible[:5], loop.control(db)["base"])
        try:
            integrate(db, directory, batch)
        except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as exc:
            stage(db, batch, "held", str(exc))
