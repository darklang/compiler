#!/usr/bin/env python3
"""Schedule interactive compiler optimization investigations in Herdr."""

import argparse
import contextlib
import fcntl
import io
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import textwrap
import time
import unicodedata

REPO = "darklang/compiler"
MAIN = "origin/main"
ARCH = {"aarch64": "arm64", "amd64": "x86_64"}.get(platform.machine(), platform.machine())
TRACK = f"{ARCH}-full-cachegrind"
DARK = f"benchmarks/baselines/dark-{TRACK}.json"
RUST = f"benchmarks/references/{TRACK}/rust.json"
ROC = f"benchmarks/references/{TRACK}/roc.json"
REPORTS = {"benchmarks/RESULTS.md", "benchmarks/BASELINES.md", f"benchmarks/reports/{TRACK}.md"}
LIVE = ("starting", "active", "attention")
LIMIT = 3


def output(*args):
    result = subprocess.run(args, text=True, capture_output=True, timeout=90)
    if result.returncode:
        raise RuntimeError(f"{args[0]} {args[1]}: {(result.stderr or result.stdout)[-500:]}")
    return result.stdout.rstrip("\n")


def git(*args):
    return output("git", *args)


def herdr(*args):
    if os.getenv("HERDR_ENV") != "1":
        raise RuntimeError("Run from inside Herdr")
    data = output("herdr", *args)
    return json.loads(data)["result"] if data else None


def fetch():
    git("fetch", "origin", "refs/heads/main:refs/remotes/origin/main")
    return git("rev-parse", MAIN)


def snapshot(base, path):
    return json.loads(git("show", f"{base}:{path}"))


def losses(dark, rust, parity):
    if (dark["track"] != rust["track"] or dark["track"]["id"] != TRACK
            or dark["contract_sha256"] != rust["contract_sha256"]):
        raise ValueError("Incompatible Dark/Rust snapshots")
    refs = {r["name"]: r["instructions"] for r in rust["benchmarks"] if r["output_valid"]}
    for row in dark["benchmarks"]:
        name, count = row["name"], row["instructions"]
        if parity["benchmarks"][name]["status"] == "comparable" and count > refs.get(name, 0) > 0:
            yield name, count, refs[name]


def comparisons(base, dark, rust):
    """Validate references against the fetched revision, even in a dirty worktree."""
    sys.path.insert(0, str(Path.cwd() / "benchmarks/infrastructure"))
    try:
        from reference_snapshots import row_status
    finally:
        sys.path.pop(0)

    roc = snapshot(base, ROC) if git("ls-tree", "--name-only", base, "--", ROC) else {}
    # Use the same input and source checks as benchmark_reports.comparison_table.
    archive = subprocess.check_output(["git", "archive", base, "benchmarks/problems",
                                       "benchmarks/profiles.json", "benchmarks/PARITY.json"])
    with tempfile.TemporaryDirectory() as tmp:
        with tarfile.open(fileobj=io.BytesIO(archive)) as files:
            files.extractall(tmp, filter="data")
        root = Path(tmp) / "benchmarks"

        def counts(document, language):
            if document.get("track") != dark["track"] or document.get("language") != language:
                return {}
            return {r["name"]: r["instructions"] for r in document["benchmarks"]
                    if row_status(root, document, r, "full") == "current"}

        rust_counts, roc_counts = counts(rust, "rust"), counts(roc, "roc")
        return [(r["name"], r["instructions"], rust_counts.get(r["name"]), roc_counts.get(r["name"]))
                for r in dark["benchmarks"]]


def database(path):
    db = sqlite3.connect(path, timeout=15, isolation_level=None)
    db.row_factory = sqlite3.Row
    db.executescript("""
        CREATE TABLE IF NOT EXISTS control (
          id INTEGER PRIMARY KEY, mode TEXT, workers INTEGER, base TEXT, heartbeat INTEGER);
        INSERT OR IGNORE INTO control VALUES(1,'paused',2,'',0);
        CREATE TABLE IF NOT EXISTS queue (
          name TEXT PRIMARY KEY, dark INTEGER, rust INTEGER, priority INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS scores (
          name TEXT PRIMARY KEY, dark INTEGER, rust INTEGER, roc INTEGER);
        CREATE TABLE IF NOT EXISTS jobs (
          id INTEGER PRIMARY KEY, name TEXT, branch TEXT UNIQUE, state TEXT, phase TEXT,
          note TEXT DEFAULT '', area TEXT, workspace TEXT, pane TEXT, status TEXT,
          pr TEXT, checks TEXT, verified TEXT, base TEXT, updated INTEGER);
        CREATE UNIQUE INDEX IF NOT EXISTS claimed ON jobs(area)
          WHERE state IN ('starting','active','attention','review');
        CREATE TABLE IF NOT EXISTS events (
          timestamp INTEGER, job INTEGER, message TEXT);
        CREATE TABLE IF NOT EXISTS proposals (job INTEGER PRIMARY KEY, description TEXT);
        CREATE TABLE IF NOT EXISTS results (
          job INTEGER PRIMARY KEY, head TEXT, base TEXT, title TEXT, solution TEXT,
          before INTEGER, after INTEGER, rust INTEGER, roc INTEGER);
        CREATE TABLE IF NOT EXISTS publications (
          job INTEGER PRIMARY KEY, opened INTEGER, closed INTEGER, outcome TEXT);
    """)
    return db


@contextlib.contextmanager
def transaction(db):
    db.execute("BEGIN IMMEDIATE")
    try:
        yield
    except BaseException:
        db.rollback()
        raise
    else:
        db.commit()


def control(db):
    return db.execute("SELECT * FROM control").fetchone()


def refresh(db, base):
    if control(db)["base"] == base and db.execute("SELECT 1 FROM scores LIMIT 1").fetchone():
        return
    dark, rust = snapshot(base, DARK), snapshot(base, RUST)
    rows = list(losses(dark, rust, snapshot(base, "benchmarks/PARITY.json")))
    scores = comparisons(base, dark, rust)
    with transaction(db):
        db.execute("DELETE FROM scores")
        db.executemany("INSERT INTO scores VALUES(?,?,?,?)", scores)
        db.execute("UPDATE queue SET dark=NULL,rust=NULL")
        db.executemany("""INSERT INTO queue(name,dark,rust) VALUES(?,?,?)
            ON CONFLICT(name) DO UPDATE SET dark=excluded.dark,rust=excluded.rust""", rows)
        db.execute("UPDATE control SET base=?", (base,))


def pending(db):
    return db.execute("""SELECT *, dark*1.0/rust AS ratio FROM queue
        WHERE dark IS NOT NULL AND priority >= 0 AND name NOT IN
        (SELECT name FROM jobs WHERE state != 'retried')
        ORDER BY priority DESC, CASE name WHEN 'tinytemplate' THEN 1
        WHEN 'fannkuch' THEN 2 WHEN 'mandelbrot' THEN 3 ELSE 4 END,
        ratio DESC, dark-rust DESC, name""")


def reserve(db):
    with transaction(db):
        settings = control(db)
        active = db.execute("SELECT count(*) FROM jobs WHERE state IN (?,?,?)", LIVE).fetchone()[0]
        open_prs = db.execute("SELECT count(*) FROM jobs WHERE state='review'").fetchone()[0]
        if (settings["mode"] != "running" or active >= settings["workers"]
                or active + open_prs >= LIMIT):
            return None
        row = pending(db).fetchone()
        if row is None:
            return None
        key = db.execute("""INSERT INTO jobs(name,state,phase,base,updated)
            VALUES(?,'starting','starting',?,unixepoch())""", (row["name"], settings["base"])).lastrowid
        branch = f"opt/{key}-{row['name']}"
        db.execute("UPDATE jobs SET branch=? WHERE id=?", (branch, key))
        return job(db, key)


def job(db, key):
    row = db.execute("SELECT * FROM jobs WHERE id=?", (key,)).fetchone()
    if row is None:
        raise ValueError(f"Unknown job {key}")
    return row


def event(db, key, message, notify=False):
    db.execute("INSERT INTO events VALUES(unixepoch(),?,?)", (key, message))
    if notify:
        try:
            herdr("notification", "show", f"Optloop {key or ''}", "--body", message[:220])
        except (RuntimeError, ValueError, OSError, subprocess.TimeoutExpired) as exc:
            event(db, key, f"Notification failed: {exc}")


def update(db, row, phase, note, state="active", notify=False):
    db.execute("""UPDATE jobs SET phase=?,note=?,state=?,updated=unixepoch()
        WHERE id=?""", (phase, note, state, row["id"]))
    event(db, row["id"], f"{row['name']} · {phase} · {note}", notify)


def adjust(db, command, name):
    with transaction(db):
        if not db.execute("SELECT 1 FROM queue WHERE name=? AND dark IS NOT NULL", (name,)).fetchone():
            raise ValueError(f"{name} isn't a current loss")
        if db.execute("""SELECT 1 FROM jobs WHERE name=? AND state IN
                ('active','starting','attention','review')""", (name,)).fetchone():
            raise ValueError("Already assigned. Redirect this worker in Herdr.")
        if command == "retry":
            db.execute("UPDATE jobs SET state='retried' WHERE name=?", (name,))
        priority = -1 if command == "skip" else time.time_ns()
        db.execute("UPDATE queue SET priority=? WHERE name=?", (priority, name))


@contextlib.contextmanager
def lock(path):
    with path.open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


def capacity():
    check = subprocess.run(["agentglass", "wait", "--check", "--max", "2"],
                           capture_output=True, timeout=30)
    if check.returncode == 3:
        return False
    check.check_returncode()
    cpus = os.cpu_count() or 1
    processes = output("ps", "-eo", "comm,pcpu,rss", "--sort=-rss").splitlines()[1:20]
    busy = sum(float(p.rsplit(None, 2)[1]) >= 80 for p in processes)
    mem = output("free", "-m").splitlines()[1].split()
    return busy < 2 and int(mem[-1]) >= int(mem[1]) * 0.15 and os.getloadavg()[0] < cpus


@contextlib.contextmanager
def slot(directory, full=False):
    with contextlib.ExitStack() as stack:
        while True:
            try:
                if full:
                    stack.enter_context(lock(directory / "verification.lock"))
                try:
                    stack.enter_context(lock(directory / "heavy-1.lock"))
                except BlockingIOError:
                    stack.enter_context(lock(directory / "heavy-2.lock"))
                if capacity():
                    break
            except BlockingIOError:
                pass
            stack.close()
            print("Waiting for host capacity", flush=True)
            time.sleep(30)
        yield


def allowed(path):
    return path == DARK or path in REPORTS or path.startswith(("src/", "test/"))


def check_diff(base, revision="HEAD"):
    paths = git("diff", "--no-renames", "--name-only", "-z", base, revision).split("\0")
    forbidden = [p for p in paths if p and not allowed(p)]
    if forbidden or not any(p.startswith("src/") for p in paths):
        raise ValueError(f"Expected a compiler change and only tests and generated results: {forbidden[:8]}")


def clean_base():
    if git("status", "--porcelain"):
        raise ValueError("Commit reviewed changes first. Worktree must be clean.")
    base = fetch()
    git("merge-base", "--is-ancestor", base, "HEAD")
    check_diff(base)
    return base


def instructions(revision, name):
    return {r["name"]: r["instructions"] for r in snapshot(revision, DARK)["benchmarks"]}[name]


def verify(db, row, directory):
    db.execute("UPDATE jobs SET verified=NULL WHERE id=?", (row["id"],))
    update(db, row, "waiting", "Full verification")
    with slot(directory, full=True):
        base = clean_base()
        head = git("rev-parse", "HEAD")
        if git("diff", "--name-only", base, head, "--", "benchmarks"):
            raise ValueError("Restore generated benchmarks to the current main version before verifying")
        log_dir = Path("TestResults/optloop") / head
        log_dir.mkdir(parents=True, exist_ok=True)
        for i, args in enumerate([
            ["./build", "--ai"], ["./run-tests", "--ai"], ["dune", "runtest"],
            ["python3", "scripts/check_compiled_leaks.py"],
            ["./benchmarks/run_benchmarks.sh", "--verify-parent", "--parent", base, "full"],
            ["./benchmarks/run_benchmarks.sh", "full"],
            ["./benchmarks/bench", "report"],
        ]):
            while i and not capacity():
                time.sleep(30)
            log = log_dir / f"{i}.log"
            update(db, row, "verifying", shlex.join(args))
            print(shlex.join(args), log, flush=True)
            with log.open("w") as stream:
                subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT, check=True)
        if git("rev-parse", "HEAD") != head:
            raise ValueError("HEAD changed during verification")
        # Save the exact measured tree without staging anything in the user's index.
        changed = git("diff", "--name-only", "-z", "HEAD").split("\0")
        if any(p and p not in REPORTS | {DARK} for p in changed):
            raise ValueError("Source changes during verification")
        tree = git("stash", "create")
        tree = git("rev-parse", f"{tree or head}^{{tree}}")
        before = instructions(base, row["name"])
        after = instructions(tree, row["name"])
        if after >= before:
            raise ValueError("No recorded target improvement")
        db.execute("UPDATE jobs SET verified=?,base=? WHERE id=?", (tree, base, row["id"]))
        note = f"{before:,} → {after:,} ({after/before-1:+.2%})"
        references = db.execute("""SELECT rust,roc FROM scores,control
            WHERE scores.name=? AND control.base=?""", (row["name"], base)).fetchone()
        if references:
            measured = dict(references, before=before, after=after)
            note += f" · vs Rust {change(measured, 'rust')} · vs Roc {change(measured, 'roc')}"
        print(note)
        update(db, row, "verified", note, notify=True)


def publish(db, row, title, body, expected):
    base = clean_base()
    if base != row["base"] or git("rev-parse", "HEAD^{tree}") != row["verified"]:
        raise ValueError("Tree or main changed. Reverify before publishing.")
    if not row["area"]:
        raise ValueError("Claim an optimization area first")
    branch = row["branch"]
    opts = []
    if expected:
        if not row["pr"]:
            raise ValueError("Lease only supported for an existing PR")
        opts.append(f"--force-with-lease=refs/heads/{branch}:{expected}")
    git("push", *opts, "origin", f"HEAD:refs/heads/{branch}")
    if row["pr"]:
        url = row["pr"]
        output("gh", "pr", "edit", url, "--title", title, "--body-file", body)
    else:
        url = output("gh", "pr", "create", "--repo", REPO, "--head", branch,
                     "--base", "main", "--title", title, "--body-file", body)
    with transaction(db):
        db.execute("UPDATE jobs SET pr=?,checks=NULL WHERE id=?", (url, row["id"]))
        db.execute("INSERT OR IGNORE INTO publications(job,opened) VALUES(?,unixepoch())", (row["id"],))
        db.execute("UPDATE jobs SET state='review',phase='PR',note=?,updated=unixepoch() WHERE id=?",
                   (url, row["id"]))
    event(db, row["id"], f"{row['name']} · published {url}", True)
    print(url)


def worker(db, args, directory):
    row = db.execute("SELECT * FROM jobs WHERE branch=?", (git("branch", "--show-current"),)).fetchone()
    if not row or row["state"] not in LIVE:
        raise ValueError("Run from an active optimization worktree")
    if args.command == "claim":
        if not args.area.strip():
            raise ValueError("Claim a nonempty area")
        if not readable(args.description):
            raise ValueError("Explain what the compiler will do differently")
        with transaction(db):
            db.execute("UPDATE jobs SET area=? WHERE id=?", (args.area.strip().lower(), row["id"]))
            db.execute("INSERT OR REPLACE INTO proposals VALUES(?,?)", (row["id"], readable(args.description)))
            update(db, row, "claimed", readable(args.description))
    elif args.command == "report":
        update(db, row, args.phase, args.note, notify=args.phase in ("improved", "blocked"))
    elif args.command == "park":
        if row["pr"]:
            raise ValueError("Resolve the open PR first")
        update(db, row, "parked", args.note, "parked")
    elif args.command == "run":
        # Surface contention even while the worker is waiting inside a shell command.
        command = Path(args.argv[0]).name
        waiting, running = f"waiting for capacity · {command}", f"running · {command}"
        db.execute("UPDATE jobs SET phase=? WHERE id=?", (waiting, row["id"]))
        try:
            with slot(directory):
                db.execute("UPDATE jobs SET phase=? WHERE id=? AND phase=?", (running, row["id"], waiting))
                return subprocess.run(args.argv).returncode
        finally:
            db.execute("UPDATE jobs SET phase=? WHERE id=? AND phase IN (?,?)",
                       (row["phase"], row["id"], waiting, running))
    elif args.command == "verify":
        verify(db, row, directory)
    elif args.command == "publish":
        publish(db, row, args.title, args.body, args.lease)


def brief(db, row):
    history = db.execute("""SELECT message FROM events WHERE job IN
        (SELECT id FROM jobs WHERE name=?) ORDER BY rowid DESC LIMIT 6""", (row["name"],))
    claims = db.execute("SELECT name,area FROM jobs WHERE area IS NOT NULL AND "
                        "state IN ('active','review','attention')")
    return f"""Investigate {row['name']} on {TRACK} in this worktree. Follow AGENTS.md and
AGENTS.codex.md. You are authorized to implement, verify, commit and open a ready
PR via this controller. Never merge. No subagents. Do not edit benchmark programs,
references, inputs, profiles, infrastructure or measurements by hand. Only compiler
src/, test/ and generated native full results may change. Check open PRs for overlap.
Profile the actual overhead vs Rust. Identify a general compiler optimization, never
special-case names, constants or inputs. Demonstrate applicability on an independent
small program, include semantic boundary tests and time the compiler pass per docs.
Use at most three distinct hypotheses. If unsuccessful, save temporary patches in
ignored artifacts, report measurements and retry conditions, park and finish.
Controller commands use this absolute prefix from your worktree root on every call:
O={shlex.quote(str(Path(__file__).resolve()))}  (use python3 "$O" ... each time)
- python3 "$O" report profiling "finding" now and report phases implementing,
  testing, improved (with counts) or blocked at milestones. Start your implementing
  note with a short plain-language description of the optimization. Use a descriptive
  PR title and explain what the compiler does in the first sentence of Solution.
- Before editing, run python3 "$O" claim short-area-name "Describe the compiler change".
  Use one concrete sentence for the dashboard, e.g. "Skip the stack frame in functions
  that never touch the stack." Reclaim if the approach changes. If already claimed,
  redirect or park. Other claims: {list(map(tuple, claims))}.
- The controller computes the percentage and before/after Dark/Rust and Dark/Roc
  multipliers from the full verified snapshots. Discuss the measured change against
  BOTH references in the PR and completion report. Note unavailable comparisons.
- Use python3 "$O" run COMMAND ARGS... for ALL expensive targeted builds, tests
  and benchmarks (redirect verbose output to TestResults/). Respect host capacity.
- Review and commit code/tests, sync with origin/main per repo instructions, then
  ensure benchmarks/ matches main (including before re-verifying after a rebase).
  python3 "$O" verify runs all host gates, --verify-parent full and recording
  serialized. Inspect TestResults/optloop/<commit>/ logs and investigate all losses.
  Commit generated results separately. Reverify if sources or main change.
- Only publish with python3 "$O" publish "title" TestResults/pr.md (use PR template,
  measurements, base and exact validation). No direct push or gh pr create.
- If no viable change: python3 "$O" park "hypotheses, measurements, reasons, retry condition".
  Otherwise finish after publication. Leave decisions to the maintainer.
Prior notes for this workload: {list(r[0][:300] for r in history)}"""


def workspace(path, label):
    result = herdr("workspace", "create", "--cwd", str(path), "--label", label, "--no-focus")
    return result["workspace"]["workspace_id"], result["root_pane"]["pane_id"]


def launch(db, row):
    key = row["id"]
    path = Path.cwd().parent / f"opt-{key}-{row['name']}"
    git("worktree", "add", "-b", row["branch"], str(path), row["base"])
    workspace_id, pane = workspace(path, f"OPT {key} · {row['name']}")
    db.execute("UPDATE jobs SET workspace=?,pane=? WHERE id=?", (workspace_id, pane, key))
    dispatch(db, row, pane)


def dispatch(db, row, pane):
    name = f"opt-{row['id']}-{row['name']}"[:32]
    # Some Herdr installations start Codex automatically on workspace creation.
    time.sleep(3)
    current = next((a for a in herdr("agent", "list")["agents"] if a["pane_id"] == pane), None)
    if current:
        if current["agent"] == "codex" and current["agent_status"] == "unknown":
            herdr("agent", "wait", pane, "--until", "idle", "--until", "blocked", "--timeout", "20000")
            current = herdr("agent", "get", pane)["agent"]
        if (current["agent"] != "codex" or current["agent_status"] != "idle"
                or not current.get("interactive_ready")):
            raise RuntimeError(f"Inspect existing agent in {pane} before submitting work")
        herdr("agent", "rename", pane, name)
    else:
        herdr("agent", "start", name, "--kind", "codex", "--pane", pane)
    update(db, row, "dispatched", "Waiting for first report")
    herdr("agent", "prompt", pane, brief(db, row), "--wait", "--until", "working",
          "--until", "blocked", "--timeout", "15000")


def result(db, key):
    return db.execute("SELECT * FROM results WHERE job=?", (key,)).fetchone()


def proposal(db, row):
    record = db.execute("SELECT description FROM proposals WHERE job=?", (row["id"],)).fetchone()
    return record[0] if record else ""


def cache_result(db, row, info):
    """Keep the last published numbers visible during rebases and verification."""
    head = info["headRefOid"]
    summary = re.search(r"^## Solution\s*\n(.*?)(?=^## |\Z)", info["body"], re.M | re.S)
    solution = readable(summary[1]) if summary else ""
    old = result(db, row["id"])
    if old and old["head"] == head:
        if old["title"] != info["title"] or old["solution"] != solution:
            db.execute("UPDATE results SET title=?,solution=? WHERE job=?",
                       (readable(info["title"]), solution, row["id"]))
        return
    if info["state"] != "OPEN":
        return
    base = git("merge-base", head, control(db)["base"])
    dark = snapshot(base, DARK)
    scores = comparisons(base, dark, snapshot(base, RUST))
    _, before, rust, roc = next(r for r in scores if r[0] == row["name"])
    candidate = snapshot(head, DARK)
    if dark["track"] != candidate["track"] or dark["contract_sha256"] != candidate["contract_sha256"]:
        raise ValueError("Incompatible PR workload contract")
    after = next(r["instructions"] for r in candidate["benchmarks"] if r["name"] == row["name"])
    db.execute("INSERT OR REPLACE INTO results VALUES(?,?,?,?,?,?,?,?,?)",
               (row["id"], head, base, readable(info["title"]), solution, before, after, rust, roc))
    r = result(db, row["id"])
    detail = proposal(db, row) or r["title"]
    event(db, row["id"], f"{row['name']} · {improvement(r)} · Rust {change(r,'rust')}   "
          f"Roc {change(r,'roc')}   {detail}", notify=True)


def improvement(r):
    return f"{r['after']/r['before']-1:+.2%}"


def change(r, key):
    ref = r[key]
    return f"{r['before']/ref:.3f}× → {r['after']/ref:.3f}×" if ref else "—"


def show_job(db, key):
    row = job(db, key)
    r = result(db, key)
    print(f"OPT {key} · {row['name']} · {row['workspace'] or 'starting'}")
    if row["pr"]:
        print(row["pr"])
    if not r:
        print(proposal(db, row) or readable(row["note"]))
        print("No published result yet.")
        return
    print(r["title"])
    if r["solution"]:
        print("\n" + textwrap.fill(r["solution"], width=min(96, shutil.get_terminal_size().columns)))
    print(f"\n{TRACK} · PR base {r['base'][:9]} → {r['head'][:9]}")
    print(f"Dark instructions   {r['before']:,} → {r['after']:,}  ({improvement(r)})")
    for key in ("rust", "roc"):
        count = f"  ({r[key]:,} reference instructions)" if r[key] else ""
        print(f"Dark / {key.title():<12} {change(r, key)}{count}")
    print(f"\nCurrent status   {row['checks'] if row['state']=='review' else row['phase']}")


def check_pr(db, row, agents):
    info = json.loads(output("gh", "pr", "view", row["pr"], "--json",
                            "state,mergeStateStatus,reviewDecision,statusCheckRollup,isDraft,title,body,headRefOid"))
    try:
        cache_result(db, row, info)
    except (RuntimeError, ValueError, KeyError, StopIteration, OSError, subprocess.SubprocessError) as exc:
        event(db, row["id"], f"Could not load PR measurements: {exc}")
    if row["state"] != "review":
        return
    if info["state"] != "OPEN":
        state = info["state"].lower()
        db.execute("UPDATE publications SET closed=unixepoch(),outcome=? WHERE job=?", (state, row["id"]))
        update(db, row, state, row["pr"], state, True)
        return
    checks = info["statusCheckRollup"]
    results = {c.get("conclusion") or c.get("state") or "PENDING" for c in checks}
    status = "waiting for CI"
    if results & {"FAILURE", "ERROR", "CANCELLED", "TIMED_OUT"}:
        status = "CI failed"
    elif info["reviewDecision"] == "CHANGES_REQUESTED":
        status = "changes requested"
    elif results and results <= {"SUCCESS", "SKIPPED", "NEUTRAL"}:
        status = "waiting for review"
        if (info["reviewDecision"] == "APPROVED" and info["mergeStateStatus"] == "CLEAN"
                and not info["isDraft"]):
            status = "ready for merge decision"
    if row["base"] != control(db)["base"]:
        status = "needs rebase"
    elif info.get("isDraft"):
        status = "draft"
    elif info.get("mergeStateStatus") == "DIRTY":
        status = "conflicts"
    if status != row["checks"]:
        db.execute("UPDATE jobs SET checks=? WHERE id=?", (status, row["id"]))
        event(db, row["id"], f"{row['name']} · {status} · {row['pr']}", status != "waiting for CI")
    agent = agents.get(row["pane"])
    if (status == "needs rebase" and control(db)["mode"] == "running" and agent
            and agent["agent_status"] in ("done", "idle") and agent.get("interactive_ready")
            and db.execute("SELECT count(*) FROM jobs WHERE state IN (?,?,?)", LIVE).fetchone()[0]
            < control(db)["workers"]):
        update(db, row, "syncing", "Refreshing PR against main")
        herdr("agent", "prompt", row["pane"], f"""Refresh your PR {row['pr']} against origin/main.
Follow AGENTS.codex.md rebase rules, including fetching the topic and saving
the verified expected SHA before rebase. Stop on shared history or remote changes.
Regenerate reports per policy, reverify and publish to the SAME PR via the
controller as before, appending --lease EXPECTED_SHA only for a rewritten tip.
Never merge. If superseded, report blocked and explain.""")


def monitor(db, poll_prs):
    agents = {a["pane_id"]: a for a in herdr("agent", "list")["agents"]}
    rows = db.execute("SELECT * FROM jobs WHERE state IN ('starting','active','attention','review')")
    for row in rows.fetchall():
        key = row["id"]
        agent = agents.get(row["pane"])
        if agent and agent.get("name") != f"opt-{key}-{row['name']}"[:32]:
            agent = None
        status = agent["agent_status"] if agent else "missing"
        if poll_prs and row["pr"]:
            check_pr(db, row, agents if agent else {})
        if row["workspace"] and agent:
            try:
                workspace_status(db, job(db, key), poll_prs)
            except (RuntimeError, ValueError, OSError, KeyError, subprocess.SubprocessError) as exc:
                event(db, key, f"Workspace update failed: {exc}")
        if row["state"] == "review":
            continue
        if status != row["status"]:
            db.execute("UPDATE jobs SET status=? WHERE id=?", (status, key))
            if status in ("missing", "idle", "done", "blocked", "unknown"):
                event(db, key, f"{row['name']} · {status} before completion. Inspect workspace.", True)


def workspace_status(db, row, poll_prs):
    workspace_id = row["workspace"]
    phase = (row["checks"] or "checking CI") if row["state"] == "review" else row["phase"]
    tokens = ["--token", f"phase={phase}"]
    r = result(db, row["id"])
    if r:
        tokens += ["--token", f"rust={change(r, 'rust')}", "--token", f"roc={change(r, 'roc')}"]
        if poll_prs:
            label = herdr("workspace", "get", workspace_id)["workspace"]["label"]
            original = f"OPT {row['id']} · {row['name']}"
            revised = f"{original} · {improvement(r)}"
            if label != revised and re.fullmatch(re.escape(original) + r"( · [+-]\d+\.\d+%)?", label):
                herdr("workspace", "rename", workspace_id, revised)
    herdr("workspace", "report-metadata", workspace_id, "--source", "optloop",
          *tokens, "--ttl-ms", "120000")


# Keep semantic labels and arrows in monochrome terminals and redirected logs.
MINT, CORAL, GOLD, SKY, LILAC, MUTED = 79, 210, 221, 117, 183, 246
ANSI = re.compile(r"\033\[[0-9;]*m")


def cells(text):
    return sum(0 if unicodedata.combining(ch) else 2 if unicodedata.east_asian_width(ch) in "WF" else 1
               for ch in ANSI.sub("", text))


def clip(text, width):
    """Truncate in display cells, never in the middle of an ANSI sequence."""
    if cells(text) <= width:
        return text
    parts, used = [], 0
    for part in re.findall(r"\033\[[0-9;]*m|.", text):
        used += cells(part)
        if used >= width:
            break
        parts.append(part)
    return "".join(parts) + "…" + ("\033[0m" if "\033" in text else "")


def readable(note):
    note = " ".join("".join(c if c.isprintable() else " " for c in note).split())
    for command, label in (
        ("./build --ai", "Building the compiler"),
        ("./run-tests --ai", "Running the host test suite"),
        ("dune runtest", "Running native and tooling tests"),
        ("python3 scripts/check_compiled_leaks.py", "Checking for leaks"),
        ("./benchmarks/run_benchmarks.sh --verify-parent", "Comparing with the parent"),
        ("./benchmarks/run_benchmarks.sh full", "Recording the full benchmark suite"),
        ("./benchmarks/bench report", "Generating benchmark reports"),
    ):
        if note.startswith(command):
            return label
    return note


def benchmark_grid(scores, active, width, available, page, paint):
    """Fill panels downwards, with a stable rank order across pages and resizes."""
    name_width = max(9, max(len(r["name"]) for r in scores))
    ratio_width = max(8, max((len(f"↑{r['dark']/r[key]:.3f}×")
                              for r in scores for key in ("rust", "roc") if r[key]), default=0))
    compact = name_width + 2 + 2 * (ratio_width + 1)
    columns = 2 if width >= 2 * compact + 3 else 1
    height = (len(scores) + columns - 1) // columns
    if available and height > available:
        columns = min(3, max(1, (width + 3) // (compact + 3)))
        height = min(available, (len(scores) + columns - 1) // columns)
    panel = (width - 3 * (columns - 1)) // columns
    size = columns * height
    pages = (len(scores) + size - 1) // size
    start = (page % pages) * size
    shown = scores[start:start + size]
    # Drop raw counts in smaller panes before sacrificing either comparison.
    fields = {k: 2 + max(len(k), max(len(f"{r[k] or 0:,}") for r in scores))
              for k in ("dark", "rust", "roc")}
    if panel < compact + sum(fields.values()):
        fields = {"dark": fields["dark"]} if panel >= compact + fields["dark"] else {}
    label_width = panel - 2 - 2 * (ratio_width + 1) - sum(fields.values())

    def ratio(dark, reference):
        if not reference:
            return paint("—".rjust(ratio_width), MUTED)
        arrow, tone = ("↓", MINT) if dark < reference else ("↑", CORAL) if dark > reference else ("=", MUTED)
        return paint(f"{arrow}{dark/reference:.3f}×".rjust(ratio_width), tone)

    def row(r):
        name = r["name"]
        label = name.ljust(label_width)
        label = paint("● " + label, SKY, True) if name in active else "  " + label
        values = "".join(paint((f"{r[k]:,}" if r[k] else "—").rjust(n), MUTED)
                         for k, n in fields.items())
        return label + values + " " + ratio(r["dark"], r["rust"]) + " " + ratio(r["dark"], r["roc"])

    headings = "  " + "Benchmark".ljust(label_width)
    headings += "".join(k.title().rjust(n) for k, n in fields.items())
    headings += " " + "vs Rust".rjust(ratio_width) + " " + "vs Roc".rjust(ratio_width)
    divider = paint(" │ ", MUTED)
    lines = [divider.join([paint(headings, SKY, True)] * columns)]
    spacious = available is None or available >= height + (height - 1) // 6
    for i in range(min(height, len(shown))):
        if spacious and i and i % 6 == 0:
            lines.append(divider.join([paint("┄" * panel, MUTED)] * columns))
        lines.append(divider.join(row(shown[j]) for j in range(i, len(shown), height)))
    return lines, f"  ·  page {page % pages + 1}/{pages}" if pages > 1 else ""


def render_dashboard(db, width, height=None, color=False, page=0):
    def paint(text, tone, bold=False):
        if not color:
            return text
        weight = "1;" if bold else ""
        return f"\033[{weight}38;5;{tone}m{text}\033[0m"

    def section(title, extra=""):
        heading = paint(title, SKY, True) + extra + "  "
        return heading + paint("─" * max(0, width - cells(heading)), MUTED)

    c = control(db)
    age = int(time.time()) - c["heartbeat"]
    health = "No heartbeat" if not c["heartbeat"] else "Controller offline?" if age > 150 else f"Updated {age}s ago"
    jobs = db.execute("""SELECT * FROM jobs WHERE state IN ('active','attention','starting','review')
                         ORDER BY id""").fetchall()
    scores = db.execute("""SELECT * FROM scores ORDER BY dark*1.0/rust DESC, name""").fetchall()
    active = {r["name"] for r in jobs if r["state"] != "review"}
    opened, merged = db.execute("""SELECT count(*) FILTER (WHERE opened>=unixepoch('now','-6 hours')),
        count(*) FILTER (WHERE outcome='merged' AND closed>=unixepoch('now','-6 hours'))
        FROM publications""").fetchone()
    parked = db.execute("""SELECT count(*) FROM jobs WHERE state='parked'
                           AND updated>=unixepoch('now','-6 hours')""").fetchone()[0]
    mode = paint("● " + c["mode"].upper(), MINT if c["mode"] == "running" else GOLD, True)
    summary = f"{len(active)}/{c['workers']} workers   {sum(bool(r['pr']) for r in jobs)} open PRs"
    lines = [paint("⚡ OPTLOOP", LILAC, True) + "   " + mode + "   "
             + (summary + "   " if width >= 68 else "") + paint(health, CORAL if age > 150 else MUTED)]
    track = TRACK if width >= 94 else ARCH
    stats = f"Last 6h   {opened} opened   {merged} merged   {parked} parked"
    lines.append(paint(f"   {track}  ·  main {c['base'][:9]}  ·  {stats}" if width >= 76 else summary, MUTED))
    lines.append(section("🔧 OPTIMIZATIONS", paint("   Last published PR vs its base   ·   optloop show ID", MUTED)
                         if width >= 74 else ""))
    for job_row in jobs:
        review = job_row["state"] == "review"
        phase = (job_row["checks"] or "checking CI") if review else job_row["phase"]
        if not review and job_row["status"] in ("missing", "idle", "done", "unknown", "blocked"):
            phase = f"{job_row['status']} · {phase}"
        tone = LILAC if review else SKY
        if phase in ("improved", "verified", "ready for merge decision"):
            tone = MINT
        elif any(word in phase for word in ("blocked", "failed", "error", "conflicts", "missing")):
            tone = CORAL
        elif phase.startswith(("waiting", "needs", "idle", "unknown", "done", "changes")):
            tone = GOLD
        pr = f"PR #{job_row['pr'].rsplit('/', 1)[-1]}" if job_row["pr"] else ""
        r = result(db, job_row["id"])
        label = f"  OPT {job_row['id']:<3} {job_row['name']:<16}"
        phase = readable(phase[:1].upper() + phase[1:])
        line = paint(label, SKY, True) + paint(f"{pr:<9}", LILAC) + paint(phase.ljust(17), tone, True)
        if width >= 90:
            line += paint(f" {job_row['workspace'] or '…':<5}", MUTED)
        description = proposal(db, job_row) or (r["title"] if r else readable(job_row["note"]))
        if width >= 112:
            lines.append(line + "  " + description)
        else:
            lines.extend([line, "    " + description])
        if not r and job_row["phase"] == "verified":
            lines.append("    " + paint(job_row["note"], MINT))
        if r:
            if r["solution"] and width >= 112 and (height is None or height >= 46):
                lines.append("    " + paint(r["solution"].split(". ")[0].rstrip(".") + ".", MUTED))
            delta = paint(improvement(r), MINT if r["after"] < r["before"] else CORAL, True)
            rust = paint(f"vs Rust  {change(r, 'rust')}", GOLD)
            roc = paint(f"vs Roc  {change(r, 'roc')}", LILAC)
            if width >= 68:
                detail = f"    {delta}    {rust}    {roc}"
                if width >= 112:
                    detail += paint(f"    {r['before']:,} → {r['after']:,} instructions   ·   base {r['base'][:9]}", MUTED)
                lines.append(detail)
            else:
                lines.extend([f"    {delta}   {rust}", f"              {roc}"])
    if not jobs:
        lines.append(paint("  No active investigations", MUTED))
    queue = "   ·   ".join(r["name"] for r in pending(db).fetchmany(6 if width >= 99 else 3))
    lines.append(paint("  Next   ", GOLD, True) + (queue or "Queue empty"))
    lines.append("")
    if scores:
        if height and height < len(lines) + 7:
            # Even the smallest split needs room for at least one benchmark.
            lines = lines[:1] + [f"  OPT {r['id']}  {r['name']}  ·  {r['phase']}" for r in jobs][:max(0, height - 5)]
        def wins(key):
            valid = [r for r in scores if r[key]]
            return f"{sum(r['dark'] < r[key] for r in valid)}/{len(valid)}" if valid else "—"

        available = max(1, height - len(lines) - 3) if height else None
        grid, paging = benchmark_grid(scores, active, width, available, page, paint)
        summary = f"   Dark wins   Rust {wins('rust')}   ·   Roc {wins('roc')}"
        lines.append(section(f"📊 MAIN · {len(scores)} BENCHMARKS{paging}", summary if width >= 75 else ""))
        legend = paint("↓ fewer", MINT) + "   " + paint("↑ more", CORAL)
        lines.append("  " + legend + ("   Dark / reference instructions   ·   " + paint("● active", SKY)
                                      if width >= 65 else "   instructions")
                     + (paint("   ·   Roc is informational", MUTED) if width >= 97 else ""))
        lines.extend(grid)
    else:
        lines.append(section("📊 BENCHMARKS"))
        lines.append("  Waiting for the first snapshot from main")
    room = min(10, height - len(lines) - 2) if height else 10
    if room > 0:
        lines.extend(["", section("🕒 RECENT ACTIVITY", paint("   UTC", MUTED))])
        for r in db.execute("""SELECT time(timestamp,'unixepoch') t,job,message FROM events
                               ORDER BY rowid DESC LIMIT ?""", (room,)):
            parts = r["message"].split(" · ", 2)
            line = paint(f"  {r['t']}   ", MUTED)
            if r["job"] and len(parts) == 3:
                name, phase, detail = parts
                phase = readable(phase)
                line += paint(f"{name:<17}", SKY) + paint(f"{phase:<15} ", LILAC) + readable(detail)
            else:
                line += readable(r["message"])
            lines.append(line)
    return "\n".join(clip(line, width) for line in lines[:height])


def dashboard(db, live=False, page=0):
    terminal = sys.stdout.isatty() and os.getenv("TERM") != "dumb"
    size = shutil.get_terminal_size((146, 50))
    width = max(1, size.columns - 1) if terminal else 145
    height = max(1, size.lines - 1) if terminal and live else None
    frame = render_dashboard(db, width, height, terminal and not os.getenv("NO_COLOR"), page)
    print(("\033[H\033[2J" if terminal and live else "") + frame, flush=True)


def serve(db, directory, workers):
    with lock(directory / "controller.lock"):
        db.execute("UPDATE control SET mode='running',workers=?", (workers,))
        page = 0
        poll_at = 0
        while True:
            db.execute("UPDATE control SET heartbeat=unixepoch()")
            try:
                poll = time.monotonic() >= poll_at
                if poll:
                    refresh(db, fetch())
                monitor(db, poll)
                if poll:
                    poll_at = time.monotonic() + 90
                if row := reserve(db):
                    try:
                        launch(db, row)
                    except (OSError, ValueError, RuntimeError, KeyError, subprocess.TimeoutExpired) as exc:
                        update(db, row, "launch error", str(exc), "attention", True)
                        db.execute("UPDATE control SET mode='paused'")
                if control(db)["mode"] == "draining" and not db.execute(
                        "SELECT 1 FROM jobs WHERE state IN (?,?,?)", LIVE).fetchone():
                    db.execute("UPDATE control SET mode='paused'")
                    event(db, None, "Drained", True)
            except (OSError, ValueError, RuntimeError, KeyError, subprocess.TimeoutExpired) as exc:
                event(db, None, f"Controller: {exc}")
            dashboard(db, live=True, page=page)
            page += 1
            time.sleep(20)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    start = sub.add_parser("start", help="Run the controller and dashboard in this pane")
    start.add_argument("--workers", type=int, choices=range(1, LIMIT + 1), default=2)
    for name in ("pause", "resume", "drain", "status", "dashboard", "verify"):
        sub.add_parser(name)
    for name in ("prioritize", "skip", "retry"):
        sub.add_parser(name).add_argument("benchmark")
    abandon = sub.add_parser("retire", help="Release an abandoned job without deleting its worktree")
    abandon.add_argument("id", type=int)
    abandon.add_argument("reason")
    sub.add_parser("history").add_argument("benchmark")
    sub.add_parser("show", help="Explain an optimization and its PR measurements").add_argument("id", type=int)
    claim = sub.add_parser("claim")
    claim.add_argument("area")
    claim.add_argument("description", help="One sentence explaining the compiler change")
    report = sub.add_parser("report")
    report.add_argument("phase")
    report.add_argument("note")
    sub.add_parser("park").add_argument("note")
    run = sub.add_parser("run")
    run.add_argument("argv", nargs=argparse.REMAINDER)
    publish_parser = sub.add_parser("publish")
    publish_parser.add_argument("title")
    publish_parser.add_argument("body", type=Path)
    publish_parser.add_argument("--lease")
    args = parser.parse_args()
    directory = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")) / "optloop"
    directory.mkdir(exist_ok=True)
    os.chdir(git("rev-parse", "--show-toplevel"))
    db = database(directory / "queue.sqlite")
    if args.command == "start":
        herdr("agent", "list")
        serve(db, directory, args.workers)
    elif args.command in ("pause", "resume", "drain"):
        mode = {"pause": "paused", "resume": "running", "drain": "draining"}[args.command]
        db.execute("UPDATE control SET mode=?", (mode,))
    elif args.command in ("prioritize", "skip", "retry"):
        adjust(db, args.command, args.benchmark)
    elif args.command == "retire":
        with transaction(db):
            row = job(db, args.id)
            if row["pr"] or row["state"] not in LIVE or row["status"] == "working":
                raise ValueError("Only retire inactive, unpublished workers")
            update(db, row, "parked", args.reason, "parked")
    elif args.command == "show":
        return show_job(db, args.id)
    elif args.command == "history":
        for row in db.execute("""SELECT datetime(timestamp,'unixepoch'),job,message FROM events
            JOIN jobs ON events.job=jobs.id WHERE name=? ORDER BY events.rowid""", (args.benchmark,)):
            print(*row)
        return
    elif args.command == "dashboard":
        page = 0
        while True:
            dashboard(db, live=True, page=page)
            page += 1
            time.sleep(10)
    elif args.command != "status":
        if args.command == "run" and not args.argv:
            parser.error("run needs a command")
        return worker(db, args, directory)
    dashboard(db)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
    except (ValueError, KeyError, RuntimeError, sqlite3.Error, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"optloop: {error}")
