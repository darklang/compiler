#!/usr/bin/env python3
"""Schedule interactive compiler optimization investigations in Herdr."""

import argparse
import contextlib
from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import select
import shlex
import shutil
import sqlite3
import statistics
import subprocess
import sys
import tarfile
import tempfile
import termios
import textwrap
import time
import tty
import unicodedata

import optloop_review as review
import optloop_suite as suite

BACKLOG = 8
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
        CREATE TABLE IF NOT EXISTS changes (
          job INTEGER, head TEXT, base TEXT, recorded INTEGER, workloads INTEGER,
          rust_before REAL, rust_after REAL, roc_before REAL, roc_after REAL,
          PRIMARY KEY (job,head));
        CREATE TABLE IF NOT EXISTS measured_main (
          base TEXT, track TEXT, document TEXT NOT NULL, PRIMARY KEY(base,track));
        CREATE TABLE IF NOT EXISTS evidence (
          head TEXT PRIMARY KEY, base TEXT NOT NULL, document TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS compile_times (
          head TEXT PRIMARY KEY, base TEXT NOT NULL, target TEXT NOT NULL, samples TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS assessments (
          job INTEGER, head TEXT, decision TEXT NOT NULL, reason TEXT NOT NULL,
          evidence TEXT NOT NULL, PRIMARY KEY(job,head));
        CREATE TABLE IF NOT EXISTS train (
          number INTEGER PRIMARY KEY, head TEXT NOT NULL, title TEXT NOT NULL,
          state TEXT NOT NULL, detail TEXT NOT NULL, queued INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS batch_prs (
          batch INTEGER, number INTEGER, head TEXT, PRIMARY KEY(batch,number));
        CREATE TABLE IF NOT EXISTS batches (
          id INTEGER PRIMARY KEY, state TEXT NOT NULL, base TEXT, head TEXT, pr TEXT,
          detail TEXT NOT NULL, summary TEXT, size INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS batch_steps (
          batch INTEGER, job INTEGER, head TEXT, summary TEXT,
          PRIMARY KEY(batch,job));
        CREATE TABLE IF NOT EXISTS members (
          batch INTEGER, job INTEGER, head TEXT, PRIMARY KEY(batch,job));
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


def main_snapshot(db, base):
    row = db.execute("SELECT document FROM measured_main WHERE base=? AND track=?", (base, TRACK)).fetchone()
    return json.loads(row[0]) if row else snapshot(base, DARK)


def refresh(db, base, measured=None):
    if measured is None and control(db)["base"] == base and db.execute("SELECT 1 FROM scores LIMIT 1").fetchone():
        return
    dark = measured if measured is not None else main_snapshot(db, base)
    rust = snapshot(base, RUST)
    rows = list(losses(dark, rust, snapshot(base, "benchmarks/PARITY.json")))
    scores = comparisons(base, dark, rust)
    with transaction(db):
        if measured is not None:
            db.execute("INSERT OR REPLACE INTO measured_main VALUES(?,?,?)", (base, TRACK, json.dumps(measured)))
            if control(db)["base"] != base:
                return  # Main advanced while the batch was measuring its parent.
        db.execute("DELETE FROM scores")
        db.executemany("INSERT INTO scores VALUES(?,?,?,?)", scores)
        db.execute("UPDATE queue SET dark=NULL,rust=NULL")
        db.executemany("""INSERT INTO queue(name,dark,rust) VALUES(?,?,?)
            ON CONFLICT(name) DO UPDATE SET dark=excluded.dark,rust=excluded.rust""", rows)
        db.execute("UPDATE control SET base=?", (base,))


def register_compiler_work(db):
    db.executemany("INSERT OR IGNORE INTO queue(name) VALUES(?)", [(n,) for n in suite.TARGETS])


def pending(db):
    # Schedule one compiler investigation after two runtime assignments. Rotate
    # targets by least recently attempted, even across controller restarts.
    recent = db.execute("SELECT name FROM jobs ORDER BY id DESC LIMIT 2").fetchall()
    due = len(recent) == 2 and all(r[0] not in suite.TARGETS for r in recent)
    busy = any(r[0] in suite.TARGETS for r in db.execute(
        "SELECT name FROM jobs WHERE state IN (?,?,?)", LIVE))
    targets = json.dumps([] if busy else list(suite.TARGETS))
    return db.execute("""WITH eligible AS (
        SELECT *, dark*1.0/rust AS ratio, name IN (SELECT value FROM json_each(?)) AS compiler,
               (SELECT max(id) FROM jobs WHERE jobs.name=queue.name) AS last
        FROM queue WHERE priority >= 0)
        SELECT * FROM eligible WHERE (dark IS NOT NULL OR compiler)
        AND NOT EXISTS (SELECT 1 FROM jobs WHERE id=last AND state NOT IN ('retried','merged','integrated'))
        ORDER BY priority DESC, compiler=? DESC, CASE WHEN compiler THEN coalesce(last,0) END,
        CASE name WHEN 'tinytemplate' THEN 1 WHEN 'fannkuch' THEN 2 WHEN 'mandelbrot' THEN 3 ELSE 4 END,
        ratio DESC, dark-rust DESC, name""", (targets, due))


def backlog(db):
    return db.execute("SELECT count(*) FROM jobs WHERE state='review' OR "
                      "(pr IS NOT NULL AND state IN (?,?,?))", LIVE).fetchone()[0]


def reserve(db):
    with transaction(db):
        settings = control(db)
        active = db.execute("SELECT count(*) FROM jobs WHERE state IN (?,?,?)", LIVE).fetchone()[0]
        if (settings["mode"] != "running" or active >= settings["workers"]
                or backlog(db) > BACKLOG):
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
        if name not in suite.TARGETS and not db.execute(
                "SELECT 1 FROM queue WHERE name=? AND dark IS NOT NULL", (name,)).fetchone():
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


def check_diff(base, revision="HEAD", *, suite_work=False):
    paths = git("diff", "--no-renames", "--name-only", "-z", base, revision).split("\0")
    forbidden = [p for p in paths if p and not allowed(p)]
    roots = ("src/", "test/test-suite-tooling/") if suite_work else ("src/",)
    if forbidden or not any(p.startswith(roots) for p in paths):
        raise ValueError(f"Expected a compiler change and only tests and generated results: {forbidden[:8]}")


def clean_base(*, suite_work=False):
    if git("status", "--porcelain"):
        raise ValueError("Commit reviewed changes first. Worktree must be clean.")
    base = fetch()
    git("merge-base", "--is-ancestor", base, "HEAD")
    check_diff(base, suite_work=suite_work)
    return base


def counts(document):
    rows = document["benchmarks"]
    data = {r["name"]: r["instructions"] for r in rows}
    if not data or len(data) != len(rows):
        raise ValueError("Invalid benchmark membership")
    return data


def instructions(revision, name):
    return counts(snapshot(revision, DARK))[name]


def gates(base, record=False):
    commands = [["./build", "--ai"], ["./run-tests", "--ai"], ["dune", "runtest"],
                ["python3", "scripts/check_compiled_leaks.py"],
                ["./benchmarks/run_benchmarks.sh", "--verify-parent", "--parent", base, "full"]]
    if record:
        commands.extend([["./benchmarks/run_benchmarks.sh", "full"], ["./benchmarks/bench", "report"]])
    return commands


def run_gates(base, logs, status, record=False, intermediate=False, profile=False):
    logs.mkdir(parents=True, exist_ok=True)
    for i, args in enumerate(gates(base, record)):
        if i == 1 and profile:
            args = suite.command(logs)
        elif intermediate and i in (1, 2, 3):
            continue
        while i and not capacity():
            time.sleep(30)
        status(shlex.join(args))
        with (logs / f"{i}.log").open("w") as stream:
            subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT, check=True)


def measurements(base, head, log):
    # Read only this verification's results, never a previous run in the same worktree.
    paths = re.findall(r"Results saved to: (.+)", ANSI.sub("", log.read_text()))
    if len(paths) != 1:
        raise ValueError("No unique benchmark results directory")
    folder = Path(paths[0].strip()).resolve()
    if (folder.parent != Path("benchmarks/results").resolve()
            or (folder / "compiler_version.txt").read_text().splitlines()[0] != head):
        raise ValueError("Results are not from this verification")
    document = snapshot(base, DARK)
    for r in document["benchmarks"]:
        data = json.loads((folder / (r["name"] + "_cachegrind.json")).read_text())
        counts = [v["instructions"] for v in data["results"] if v["language"] == "dark"]
        if data["benchmark"] != r["name"] or len(counts) != 1 or type(counts[0]) is not int or counts[0] <= 0:
            raise ValueError("Missing or invalid Dark measurement")
        r["instructions"] = counts[0]
    return document


def candidate_snapshot(db, base, head):
    row = db.execute("SELECT document FROM evidence WHERE head=? AND base=?", (head, base)).fetchone()
    return json.loads(row[0]) if row else snapshot(head, DARK)


def local_discovery(db, row, head):
    # Missing CircleCI checks are only expected for an exact, locally verified discovery.
    return bool(db.execute("SELECT 1 FROM evidence WHERE head=? AND base=?", (head, row["base"])).fetchone()
                and git("rev-parse", head + "^{tree}") == row["verified"]
                and git("log", "-1", "--format=%s", head).startswith("[skip ci] "))


def compare_suite(base, logs, status):
    """Compare the candidate host gate with the complete suite at its parent."""
    baseline = (logs / "parent").resolve()
    baseline.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="optloop-suite-") as tmp:
        parent = Path(tmp) / "parent"
        git("worktree", "add", "--detach", str(parent), base)
        try:
            for args in (["./build", "--ai"], suite.command(baseline)):
                status("Parent " + shlex.join(args))
                while not capacity():
                    time.sleep(30)
                with (baseline / (Path(args[0]).name + ".log")).open("w") as log:
                    subprocess.run(args, cwd=parent, stdout=log, stderr=subprocess.STDOUT, check=True)
            return suite.compare(baseline, logs)
        finally:
            git("worktree", "remove", str(parent))


def verify(db, row, directory):
    db.execute("UPDATE jobs SET verified=NULL WHERE id=?", (row["id"],))
    update(db, row, "waiting", "Full verification")
    with slot(directory, full=True):
        name = row["name"]
        compiler = name in suite.TARGETS
        base = clean_base(suite_work=compiler)
        head = git("rev-parse", "HEAD")
        if not git("log", "-1", "--format=%s", head).startswith("[skip ci] "):
            raise ValueError("Prefix the discovery tip subject with [skip ci] before verification")
        if git("diff", "--name-only", base, head, "--", "benchmarks"):
            raise ValueError("Discovery branches must leave benchmarks unchanged")
        logs = Path("TestResults/optloop") / head
        run_gates(base, logs, lambda cmd: update(db, row, "verifying", cmd), profile=compiler)
        candidate = measurements(base, head, logs / "4.log")
        original, measured = counts(main_snapshot(db, base)), counts(candidate)
        if compiler:
            outcome = review.performance(original, measured, name)
            if outcome:
                raise ValueError(outcome[1])
            samples = compare_suite(base, logs, lambda cmd: update(db, row, "verifying", cmd))
            print(suite.report(samples))
            note = suite.summary(*suite.times(samples))
        else:
            before, after = original[name], measured[name]
            if after >= before:
                raise ValueError("No measured target improvement")
            note = f"{before:,} → {after:,} ({after/before-1:+.2%})"
            references = db.execute("""SELECT rust,roc FROM scores,control
                WHERE scores.name=? AND control.base=?""", (name, base)).fetchone()
            if references:
                result = dict(references, before=before, after=after)
                note += f" · vs Rust {change(result, 'rust')} · vs Roc {change(result, 'roc')}"
        if git("rev-parse", "HEAD") != head or git("status", "--porcelain"):
            raise ValueError("Source changes during verification")
        tree = git("rev-parse", "HEAD^{tree}")
        with transaction(db):
            if compiler:
                db.execute("INSERT OR REPLACE INTO compile_times VALUES(?,?,?,?)",
                           (head, base, name, json.dumps(samples)))
            db.execute("INSERT OR REPLACE INTO evidence VALUES(?,?,?)", (head, base, json.dumps(candidate)))
            db.execute("UPDATE jobs SET verified=?,base=? WHERE id=?", (tree, base, row["id"]))
        print(note)
        update(db, row, "verified", note, notify=True)


def publish(db, row, title, body, expected):
    base = row["base"]
    if git("rev-parse", "HEAD^{tree}") != row["verified"] or git("status", "--porcelain"):
        raise ValueError("Tree changed. Reverify before publishing.")
    if not row["area"]:
        raise ValueError("Claim an optimization area first")
    branch = row["branch"]
    head = git("rev-parse", "HEAD")
    check_diff(base, head, suite_work=row["name"] in suite.TARGETS)
    if not local_discovery(db, row, head):
        raise ValueError("No verified discovery measurements for this exact revision")
    candidate = candidate_snapshot(db, base, head)
    scores = db.execute("SELECT scores.* FROM scores,control WHERE control.base=?", (base,)).fetchall()
    if not scores:
        # A worker may have fetched main ahead of the controller's next poll.
        scores = comparisons(base, main_snapshot(db, base), snapshot(base, RUST))
    if row["name"] in suite.TARGETS:
        samples = suite.evidence(db, base, head, row["name"])
        verified_body = Path("TestResults/optloop") / head / "publication.md"
        verified_body.write_text(body.read_text().rstrip() + "\n\n## Host test suite · human verification required\n\n"
                                 + f"Compared with `{base}`. Timings are diagnostic.\n\n"
                                 + suite.report(samples) + "\n")
        body = verified_body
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
        # Capture even revisions superseded between GitHub polls.
        record_means(db, row, head, base, scores, candidate, int(time.time()))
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
    goal = """Profile the actual overhead vs Rust. Identify a general compiler optimization, never
special-case names, constants or inputs. Demonstrate applicability on an independent
small program, include semantic boundary tests and time the compiler pass per docs."""
    checks = """Before publishing, alternate fresh parent and candidate compilations on the
target and an independent representative input. Record the pass cost and median
end-to-end times per input. If any median compilation time increases by more
than 5%, investigate contention and profile the extra work. Go back to optimizing
the pass in this same worktree, preserving coverage and runtime gains. Remeasure
all inputs and reverify the final revision. Never publish over-budget work or
skip a slow input. If you cannot meet the budget, report the measurements and
park the unpublished attempt. For an existing PR, report blocked instead."""
    if row["name"] in suite.TARGETS:
        goal = suite.brief(row["name"])
        checks = """Use the same host, build, selection and batch settings for parent and
candidate. If noise obscures the result, repeat focused measurements and
show less work directly. Never trade away test coverage or code quality."""
    objective = "the full host test suite" if row["name"] in suite.TARGETS else TRACK
    return f"""Investigate {row['name']} on {objective} in this worktree. Follow AGENTS.md and
AGENTS.codex.md. You are authorized to implement, verify, commit and open a ready
PR via this controller. Never merge. No subagents. Do not edit benchmark programs,
references, inputs, profiles, benchmark infrastructure or measurements by hand.
Only src/ and test/ may change. Check open PRs for overlap.
{goal}
{checks}
Apply ARM64 optimizations on x64 too. Prefer a shared pass. For an ARM64
backend change implement the analogous x64 optimization, run appropriate
checks on both architectures and document evidence in the PR. If x64
already does this or an ISA difference prevents parity, cite the specific
implementation or constraint and flag it for human review.
Use at most three distinct hypotheses. If unsuccessful, save temporary patches in
ignored artifacts, report measurements and retry conditions, park and finish.
Controller commands use this absolute prefix from your worktree root on every call:
O={shlex.quote(str(Path(__file__).resolve()))}  (use python3 "$O" ... each time)
- python3 "$O" report profiling "finding" now and report phases implementing,
  testing, improved (with timings or counts) or blocked at milestones. Start your implementing
  note with a short plain-language description of the optimization. Use a descriptive
  PR title and explain what the compiler does in the first sentence of Solution.
- Before editing, run python3 "$O" claim short-area-name "Describe the compiler change".
  Use one concrete sentence for the dashboard, e.g. "Skip the stack frame in functions
  that never touch the stack." Reclaim if the approach changes. If already claimed,
  redirect or park. Other claims: {list(map(tuple, claims))}.
- The controller computes the percentage and before/after Dark/Rust and Dark/Roc
  multipliers from the full verified measurements. Discuss the measured change against
  BOTH references for runtime work. For compiler work, report suite seconds,
  counts of work removed and separate generated-code regression results. Note unavailable comparisons.
- Use python3 "$O" run COMMAND ARGS... for ALL expensive targeted builds, tests
  and benchmarks (redirect verbose output to TestResults/). Respect host capacity.
- Review and commit code/tests, sync with origin/main per repo instructions, then
  ensure benchmarks/ matches main (including before re-verifying after a rebase).
  Begin the last discovery commit subject with [skip ci] before verification.
  Push only via the controller. Discovery PRs stay visible without CircleCI.
  python3 "$O" verify runs all host gates and --verify-parent full. Inspect the
  logs and use the exact measurements. Never record or commit benchmark files.
  Document independent examples, boundaries, phase costs and end-to-end
  measurements for the assigned objective in the PR body.
- Publish only via python3 "$O" publish "title" TestResults/pr.md (use PR template,
  measurements, base and exact validation). No direct push or gh pr create.
  Label the PR as a frozen discovery candidate for batch integration. Do not
  merge, refresh or rebase a published discovery branch automatically.
- If repeating a landed workload, pursue a distinct remaining bottleneck.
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


def geometric_means(scores):
    """Use the full profile for each language. Never average a partial reference."""
    return tuple(statistics.geometric_mean(r[1] / r[i] for r in scores)
                 if scores and all(r[i] for r in scores) else None for i in (2, 3))


def multiple(value):
    return "—" if value is None else f"{value:.5f}×"


def mean_change(row, key):
    return f"{multiple(row[key + '_before'])} → {multiple(row[key + '_after'])}"


def record_means(db, row, head, base, scores, candidate, timestamp):
    after = {r["name"]: r["instructions"] for r in candidate["benchmarks"]}
    if set(after) != {r[0] for r in scores}:
        raise ValueError("Incompatible benchmark membership")
    rust, roc = geometric_means(scores)
    new_rust, new_roc = geometric_means([(name, after[name], a, b) for name, _, a, b in scores])
    inserted = db.execute("INSERT OR IGNORE INTO changes VALUES(?,?,?,?,?,?,?,?,?)",
                          (row["id"], head, base, timestamp, len(scores), rust, new_rust, roc, new_roc))
    if inserted.rowcount:
        message = (f"{row['name']} · geometric mean · Rust {multiple(rust)} → {multiple(new_rust)}   "
                   f"Roc {multiple(roc)} → {multiple(new_roc)}   {base[:9]} → {head[:9]}")
        db.execute("INSERT INTO events VALUES(?,?,?)", (timestamp, row["id"], message))


def backfill_means(db):
    """Include the last cached publication of older jobs, even those already merged."""
    rows = db.execute("""SELECT jobs.id,jobs.name,results.base,results.head,
        coalesce((SELECT max(timestamp) FROM events WHERE job=jobs.id
                  AND message LIKE '% · published %'),jobs.updated) AS recorded
        FROM results JOIN jobs ON jobs.id=results.job
        WHERE NOT EXISTS (SELECT 1 FROM changes WHERE job=jobs.id AND head=results.head)""")
    for row in rows.fetchall():
        try:
            base = row["base"]
            scores = comparisons(base, main_snapshot(db, base), snapshot(base, RUST))
            candidate = candidate_snapshot(db, base, row["head"])
            with transaction(db):
                record_means(db, row, row["head"], base, scores, candidate, row["recorded"])
        except (RuntimeError, ValueError, KeyError, OSError, subprocess.SubprocessError) as exc:
            event(db, row["id"], f"Could not restore PR history: {exc}")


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
    dark = main_snapshot(db, base)
    scores = comparisons(base, dark, snapshot(base, RUST))
    candidate = candidate_snapshot(db, base, head)
    if dark["track"] != candidate["track"] or dark["contract_sha256"] != candidate["contract_sha256"]:
        raise ValueError("Incompatible PR workload contract")
    if row["name"] in suite.TARGETS:
        samples = suite.evidence(db, base, head, row["name"])
        before, after = suite.times(samples)
        rust = roc = None
    else:
        _, before, rust, roc = next(r for r in scores if r[0] == row["name"])
        after = counts(candidate)[row["name"]]
    timestamp = int(time.time())
    with transaction(db):
        record_means(db, row, head, base, scores, candidate, timestamp)
        db.execute("INSERT OR REPLACE INTO results VALUES(?,?,?,?,?,?,?,?,?)",
                   (row["id"], head, base, readable(info["title"]), solution, before, after, rust, roc))
    r = result(db, row["id"])
    detail = proposal(db, row) or r["title"]
    gain = (suite.summary(before, after) if row["name"] in suite.TARGETS else
            f"{improvement(r)} · Rust {change(r,'rust')}   Roc {change(r,'roc')}")
    event(db, row["id"], f"{row['name']} · {gain}   {detail}", notify=True)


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
    decision = db.execute("SELECT * FROM assessments WHERE job=? AND head=?", (key, r["head"])).fetchone()
    if decision:
        label = ("worker follow-up" if decision["decision"] == "human" and review.worker_followup(decision["reason"])
                 else decision["decision"])
        print(f"Admission   {label} · {decision['reason']}")
        print(f"Revision    {r['head']}")
    if r["solution"]:
        print("\n" + textwrap.fill(r["solution"], width=min(96, shutil.get_terminal_size().columns)))
    print(f"\n{TRACK} · PR base {r['base'][:9]} → {r['head'][:9]}")
    if row["name"] in suite.TARGETS:
        print("Full host suite · timings are diagnostic")
        print(suite.report(suite.evidence(db, r["base"], r["head"], row["name"])))
    else:
        print(f"Dark instructions   {r['before']:,} → {r['after']:,}  ({improvement(r)})")
        for key in ("rust", "roc"):
            count = f"  ({r[key]:,} reference instructions)" if r[key] else ""
            print(f"Dark / {key.title():<12} {change(r, key)}{count}")
    means = db.execute("SELECT * FROM changes WHERE job=? AND head=?", (row["id"], r["head"])).fetchone()
    if means:
        print(f"\nGeometric mean over {means['workloads']} workloads")
        print(f"Dark / Rust   {mean_change(means, 'rust')}")
        print(f"Dark / Roc    {mean_change(means, 'roc')}")
    print(f"\nCurrent status   {row['checks'] if row['state']=='review' else row['phase']}")


def check_pr(db, row):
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
    elif info.get("isDraft"):
        status = "draft"
    elif review.ci_ready(info, local_discovery=local_discovery(db, row, info["headRefOid"])):
        status = "verified"
    db.execute("""DELETE FROM assessments WHERE job=? AND (head!=? OR evidence!=?)""",
               (row["id"], info["headRefOid"], hashlib.sha256(info["body"].encode()).hexdigest()))
    if status != row["checks"]:
        db.execute("UPDATE jobs SET checks=? WHERE id=?", (status, row["id"]))
        event(db, row["id"], f"{row['name']} · {status} · {row['pr']}", status in ("CI failed", "changes requested"))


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
            try:
                check_pr(db, row)
            except (RuntimeError, ValueError, KeyError, OSError, subprocess.SubprocessError) as exc:
                event(db, key, f"Could not refresh PR: {exc}")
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
        if row["name"] in suite.TARGETS:
            tokens += ["--token", f"tests={improvement(r)}"]
        else:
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


def benchmark_grid(scores, active, width, paint):
    """Fill panels downwards in descending Dark/Rust order."""
    name_width = max(9, max(len(r["name"]) for r in scores))
    ratio_width = max([8] + [len(f"↑{r['dark']/r['rust']:.3f}×") for r in scores if r["rust"]])
    compact = name_width + 3 + ratio_width
    columns = 2 if width >= 2 * compact + 3 else 1
    height = (len(scores) + columns - 1) // columns
    panel = (width - 3 * (columns - 1)) // columns
    # Drop raw counts in smaller panes before the multiplier.
    fields = {k: 2 + max(len(k), max(len(f"{r[k] or 0:,}") for r in scores))
              for k in ("dark", "rust")}
    if panel < compact + sum(fields.values()):
        fields = {"dark": fields["dark"]} if panel >= compact + fields["dark"] else {}
    label_width = panel - 3 - ratio_width - sum(fields.values())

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
        return label + values + " " + ratio(r["dark"], r["rust"])

    headings = "  " + "Benchmark".ljust(label_width)
    headings += "".join(k.title().rjust(n) for k, n in fields.items())
    headings += " " + "vs Rust".rjust(ratio_width)
    divider = paint(" │ ", MUTED)
    lines = [divider.join([paint(headings, SKY, True)] * columns)]
    for i in range(height):
        if i and i % 6 == 0:
            lines.append(divider.join([paint("┄" * panel, MUTED)] * columns))
        lines.append(divider.join(row(scores[j]) for j in range(i, len(scores), height)))
    return lines


def dashboard_note(text):
    return re.sub(r"\s*(?:·\s*)?(?:vs\s+)?Roc\s+(?:[\d.]+×|—)(?:\s*→\s*(?:[\d.]+×|—))?", "", readable(text))


def render_dashboard(db, width, color=False, history=10, operations=False):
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
    jobs = db.execute("""SELECT jobs.*,a.decision,a.reason FROM jobs
        LEFT JOIN results r ON r.job=jobs.id
        LEFT JOIN assessments a ON a.job=jobs.id AND a.head=r.head
        WHERE state IN ('active','attention','starting','review')
        ORDER BY state='review',CASE a.decision WHEN 'approved' THEN 0 WHEN 'human' THEN 1
        WHEN 'rejected' THEN 3 ELSE 2 END,id""").fetchall()
    scores = db.execute("""SELECT * FROM scores ORDER BY dark*1.0/rust DESC, name""").fetchall()
    active = {r["name"] for r in jobs if r["state"] != "review"}
    outstanding = backlog(db)
    tabs = [paint(f"[{name}]" if operations == selected else name,
                  SKY if operations == selected else MUTED, operations == selected)
            for name, selected in (("Overview", False), ("Operations", True))]
    lines = [paint("⚡ OPTLOOP", LILAC, True) + "   " + "   ".join(tabs)
             + (paint("    " + c["mode"].upper(), MINT if c["mode"] == "running" else GOLD)
                if width >= 50 else "")]
    if operations:
        stats = db.execute("""SELECT count(*) FILTER (WHERE opened>=unixepoch('now','-6 hours')),
            count(*) FILTER (WHERE outcome='merged' AND closed>=unixepoch('now','-6 hours'))
            FROM publications""").fetchone()
        lines.append(paint(f"  {TRACK}   main {c['base'][:9]}   {health}", CORAL if age > 150 else MUTED))
        lines.append(f"  {len(active)}/{c['workers']} workers   {outstanding} outstanding")
        lines.append(paint(f"  Last 6h   {stats[0]} opened   {stats[1]} landed", MUTED))
        if outstanding > BACKLOG and c["mode"] == "running":
            lines.append(paint(f"  Discovery resumes at {BACKLOG} outstanding", GOLD, True))
        lines.extend(["", section("🔧 WORKERS")])
        for r in jobs:
            if r["state"] != "review":
                lines.extend([f"  OPT {r['id']}  {r['name']}  {r['workspace'] or ''}   {r['phase']}",
                              paint("    " + dashboard_note(r["note"]), MUTED), ""])
        queue = "   ·   ".join(r["name"] for r in pending(db).fetchmany(6))
        lines.append(paint("  Next   ", GOLD) + (queue or "Queue empty"))
    elif scores:
        rust_mean, _ = geometric_means(scores)
        lines.append(paint("  Main geometric mean", SKY, True)
                     + paint(f"   vs Rust {multiple(rust_mean)}", GOLD, True)
                     + (paint(f"   ·   {len(scores)} workloads", MUTED) if width >= 68 else ""))
    batches = db.execute("""SELECT * FROM batches WHERE state IN ('queued','building','published','held')
                            ORDER BY state='queued',id""").fetchall()
    ordinary = db.execute("""SELECT * FROM train t WHERE state IN ('checking','eligible','changed','blocked')
        AND (t.state!='eligible' OR NOT EXISTS (SELECT 1 FROM batch_prs p JOIN batches b ON b.id=p.batch
            WHERE p.number=t.number AND p.head=t.head AND b.state IN ('queued','building','published','held')))
        ORDER BY state!='eligible',queued,number""").fetchall()
    if batches or ordinary:
        lines.extend(["", section("🚂 INTEGRATION")])
    for row in ordinary:
        label = "Queued" if row["state"] == "eligible" else row["detail"]
        lines.append(paint(f"  #{row['number']}   {label}   ", MINT if row["state"] == "eligible" else GOLD)
                     + row["title"])
    for batch in batches:
        members = db.execute("SELECT job FROM members WHERE batch=? ORDER BY job", (batch["id"],))
        names = [f"#{r[0]}" for r in db.execute("SELECT number FROM batch_prs WHERE batch=? ORDER BY rowid",
                                               (batch["id"],))]
        names.extend(f"OPT {m[0]}" for m in members)
        pr = " #" + batch["pr"].split("/")[-1] if batch["pr"] else ""
        line = f"  Batch {batch['id']}{pr} · {', '.join(names)} · {batch['state']}"
        if operations or batch["state"] in ("held", "published"):
            line += "   " + dashboard_note(batch["detail"])
        lines.append(paint(line, GOLD if batch["state"] == "held" else SKY, True))
        if batch["summary"]:
            lines.append("    " + paint(dashboard_note(batch["summary"]), MINT))
    if operations:
        lines.extend(["", section("🕒 ACTIVITY", paint("   UTC", MUTED))])
        for r in db.execute("""SELECT time(timestamp,'unixepoch') t,job,message FROM events
                               WHERE message NOT LIKE '% · geometric mean · %'
                               ORDER BY timestamp DESC,rowid DESC LIMIT ?""", (history,)):
            lines.append(paint(f"  {r['t']}   ", MUTED) + dashboard_note(r["message"]))
        return "\n".join(clip(line, width) for line in lines)
    landed = db.execute("SELECT * FROM batches WHERE state='merged' ORDER BY id DESC LIMIT 5").fetchall()
    if landed:
        lines.extend(["", section("✅ LANDED")])
        for b in landed:
            lines.append(paint(f"  Batch {b['id']}  #{b['pr'].split('/')[-1]}   {dashboard_note(b['summary'])}", MINT))
    headings = {"active": "🔬 INVESTIGATING", "approved": "🟢 APPROVED", "human": "🟡 NEEDS YOUR REVIEW",
                "followup": "🛠 WORKER FOLLOW-UP",
                "rejected": "🔴 REJECTED", "waiting": "🔍 AWAITING CHECKS OR REVIEW"}

    def group_for(row):
        if row["state"] != "review":
            return "active"
        if row["checks"] != "verified":
            return "waiting"
        if row["decision"] == "human" and review.worker_followup(row["reason"]):
            return "followup"
        return row["decision"] or "waiting"

    previous = None
    for job_row in sorted(jobs, key=lambda row: list(headings).index(group_for(row))):
        group = group_for(job_row)
        lines.append("")
        if group != previous:
            lines.append(section(headings[group]))
            previous = group
        r = result(db, job_row["id"])
        pr = "  #" + job_row["pr"].rsplit("/", 1)[-1] if job_row["pr"] else ""
        label = paint(f"  OPT {job_row['id']:<3} {job_row['name']:<16}", SKY, True) + paint(pr, LILAC)
        description = proposal(db, job_row) or (r["title"] if r else dashboard_note(job_row["note"]))
        if width >= 100:
            lines.append(label + "   " + description)
        else:
            lines.extend([label, "    " + description])
        if r and job_row["name"] in suite.TARGETS:
            lines.append(paint("    " + suite.summary(r["before"], r["after"]), SKY, True))
        elif r:
            delta = paint(improvement(r), MINT if r["after"] < r["before"] else CORAL, True)
            rust = paint(f"vs Rust  {change(r, 'rust')}", GOLD)
            lines.append(f"    {delta}   {rust}" + (paint(f"   {r['before']:,} → {r['after']:,}", MUTED)
                         if width >= 76 else ""))
        if group in ("human", "followup", "rejected"):
            lines.append(paint("    " + dashboard_note(job_row["reason"]), CORAL if group == "rejected" else GOLD))
        if group == "waiting":
            if job_row["checks"] != "verified":
                lines.append(paint("    " + (job_row["checks"] or "Waiting for CI"), MUTED))
    if scores:
        valid = [r for r in scores if r["rust"]]
        wins = sum(r["dark"] < r["rust"] for r in valid)
        lines.extend(["", section("📊 BENCHMARKS", paint(f"   {wins}/{len(valid)} ahead of Rust", MUTED))])
        lines.extend(benchmark_grid(scores, active, width, paint))
    steps = db.execute("""SELECT s.*,j.name,b.state FROM batch_steps s JOIN jobs j ON s.job=j.id
                          JOIN batches b ON b.id=s.batch WHERE b.state IN ('published','merged')
                          ORDER BY b.id DESC,s.job DESC LIMIT ?""", (history,)).fetchall()
    if steps:
        lines.extend(["", section("📈 INTEGRATION HISTORY")])
        for step in steps:
            lines.append(paint(f"  {step['head'][:9]}  {step['name']:<16} ", SKY)
                         + dashboard_note(step["summary"]) + paint("   " + step["state"], MUTED))
    changes = db.execute("""SELECT changes.*,jobs.name,jobs.pr,strftime('%m-%d %H:%M',recorded,'unixepoch') t
                            FROM changes JOIN jobs ON jobs.id=changes.job
                            ORDER BY recorded DESC,changes.rowid DESC LIMIT ?""", (history,)).fetchall()
    if changes:
        lines.extend(["", section("📈 PR HISTORY", paint("   Geometric mean · base → published revision", MUTED))])
        for r in changes:
            pr = r["pr"].rsplit("/", 1)[-1] if r["pr"] else "—"
            title = paint(f"  OPT {r['job']:<3} {r['name']:<16} #{pr:<5}", SKY)
            rust = paint(f"Rust {mean_change(r, 'rust')}", GOLD)
            if width >= 73:
                line = f"{title}  {rust}"
                if width >= 100:
                    line += paint(f"    {r['t']} UTC", MUTED)
                lines.append(line)
            else:
                lines.extend([title, f"    {rust}"])
            if r["name"] in suite.TARGETS:
                samples = suite.evidence(db, r["base"], r["head"], r["name"])
                lines.append(paint("    " + suite.summary(*suite.times(samples)), SKY))
    return "\n".join(clip(line, width) for line in lines)


def display_options():
    terminal = sys.stdout.isatty() and os.getenv("TERM") != "dumb"
    width = max(1, shutil.get_terminal_size().columns - 1) if terminal else 145
    return width, terminal and not os.getenv("NO_COLOR")


@contextlib.contextmanager
def screen():
    """Only take over a real terminal. Restore its modes even on Ctrl-C."""
    if not (sys.stdout.isatty() and sys.stdin.isatty()) or os.getenv("TERM") == "dumb":
        yield False
        return
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd)
        print("\033[?1049h\033[?25l\033[?1000h\033[?1006h", end="", flush=True)
        yield True
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
        print("\033[?1006l\033[?1000l\033[?25h\033[?1049l", end="", flush=True)


def scroll(offset, keys, lines, height):
    last = max(0, len(lines) - height)
    steps = {b"j": 1, b"k": -1, b"\033[B": 1, b"\033[A": -1,
             b"\033[6~": height, b"\033[5~": -height, b" ": height}
    for key in re.findall(rb"\x1b\[(?:<[0-9;]+[Mm]|[56]~|[ABHF])|[jk gGhb]", keys):
        if key in (b"g", b"\033[H"):
            offset = 0
        elif key in (b"G", b"\033[F"):
            offset = last
        elif key in (b"h", b"b"):
            title = "HISTORY" if key == b"h" else "BENCHMARKS"
            offset = next((i for i, line in enumerate(lines) if title in line), last)
        elif key.startswith(b"\033[<64;"):
            offset -= 3
        elif key.startswith(b"\033[<65;"):
            offset += 3
        else:
            offset += steps.get(key, 0)
        offset = min(last, max(0, offset))
    return min(last, max(0, offset))


def watch(db, interactive, view, interval):
    operations, offsets = view
    if not interactive:
        print(render_dashboard(db, *display_options()), flush=True)
        time.sleep(interval)
        return view
    deadline = time.monotonic() + interval
    size = None
    keys = b""
    while True:
        current = shutil.get_terminal_size()
        if b"\t" in keys or b"o" in keys:
            operations = not operations
            size = None
        elif operations and keys in (b"b", b"h"):
            operations = False
            size = None
        if current != size or keys:
            if current != size:
                size = current
                width, color = display_options()
                height = max(1, size.lines - 1)
                lines = render_dashboard(db, width, color, history=100, operations=operations).splitlines()
            offset = scroll(offsets[operations], keys, lines, height)
            offsets[operations] = offset
            visible = lines[offset:offset + height]
            footer = (f"  {offset + 1}–{offset + len(visible)} / {len(lines)}   "
                      "Tab switch   ↑↓ scroll   b benchmarks   h history   g top")
            footer = clip(footer, width)
            if color:
                footer = f"\033[38;5;{SKY}m{footer}\033[0m"
            print("\033[H" + "\033[K\n".join(visible + [footer]) + "\033[J", end="", flush=True)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return operations, offsets
        ready, _, _ = select.select([sys.stdin], [], [], min(1, remaining))
        keys = os.read(sys.stdin.fileno(), 1024) if ready else b""
        if ready and not keys:
            raise KeyboardInterrupt


def update_controller(directory, poll):
    # GitHub can take several seconds per PR. Keep terminal input responsive.
    with contextlib.closing(database(directory / "queue.sqlite")) as db:
        if poll:
            import optloop_integrate as integration
            refresh(db, fetch())
            integration.refresh_train(db)
        monitor(db, poll)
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


def serve(db, directory, workers):
    with lock(directory / "controller.lock"), ThreadPoolExecutor(max_workers=1) as executor, screen() as interactive:
        db.execute("UPDATE control SET mode='running',workers=?", (workers,))
        register_compiler_work(db)
        backfill_means(db)
        view = (False, [0, 0])
        poll_at = update_at = 0
        pipeline = task = None
        while True:
            db.execute("UPDATE control SET heartbeat=unixepoch()")
            if task is not None and task.done():
                try:
                    task.result()
                    if poll and control(db)["mode"] == "running" and (pipeline is None or pipeline.poll() is not None):
                        with (directory / "pipeline.log").open("a") as log:
                            pipeline = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "process"],
                                stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                                start_new_session=True)
                except (OSError, ValueError, RuntimeError, KeyError, subprocess.TimeoutExpired) as exc:
                    event(db, None, f"Controller: {exc}")
                task = None
            if task is None and time.monotonic() >= update_at:
                poll = time.monotonic() >= poll_at
                if poll:
                    poll_at = time.monotonic() + 90
                task = executor.submit(update_controller, directory, poll)
                update_at = time.monotonic() + 20
            view = watch(db, interactive, view, 3 if interactive else 20)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    start = sub.add_parser("start", help="Run the controller and dashboard in this pane")
    start.add_argument("--workers", type=int, choices=range(1, LIMIT + 1), default=2)
    enqueue = sub.add_parser("enqueue", help="Approve the current PR or a numbered PR for batch integration")
    enqueue.add_argument("number", nargs="?", type=int, help="defaults to this branch's published PR")
    sub.add_parser("dequeue", help="Withdraw an ordinary PR from integration").add_argument("number", type=int)
    for name in ("approve", "reject"):
        decision = sub.add_parser(name, help="Decide admission for a specific discovery revision")
        decision.add_argument("id", type=int)
        decision.add_argument("head")
        decision.add_argument("reason")
    sub.add_parser("retry-batch").add_argument("id", type=int)
    for name in ("pause", "resume", "drain", "status", "dashboard", "verify", "process"):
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
    if args.command == "enqueue" and not (directory / "queue.sqlite").is_file():
        raise ValueError("Use a worktree of the repository running optloop")
    directory.mkdir(exist_ok=True)
    os.chdir(git("rev-parse", "--show-toplevel"))
    db = database(directory / "queue.sqlite")
    if args.command == "start":
        herdr("agent", "list")
        serve(db, directory, args.workers)
    elif args.command == "enqueue":
        import optloop_integrate as integration
        if not control(db)["heartbeat"]:
            raise ValueError("No controller has started in this repository")
        print(integration.enqueue(db, args.number))
        if time.time() - control(db)["heartbeat"] > 150 or control(db)["mode"] != "running":
            print("Controller paused or offline · approval saved")
        return
    elif args.command == "dequeue":
        if not db.execute("DELETE FROM train WHERE number=?", (args.number,)).rowcount:
            raise ValueError("No such queued PR")
    elif args.command in ("process", "approve", "reject"):
        import optloop_integrate as integration
        if args.command == "process":
            return integration.process(db, directory)
        integration.manual(db, args.id, args.head,
                           "approved" if args.command == "approve" else "rejected", args.reason)
    elif args.command == "retry-batch":
        if not db.execute("UPDATE batches SET state='queued' WHERE id=? AND state='held'", (args.id,)).rowcount:
            raise ValueError("Only a held batch can be retried")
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
            JOIN jobs ON events.job=jobs.id WHERE name=? ORDER BY timestamp,events.rowid""", (args.benchmark,)):
            print(*row)
        return
    elif args.command == "dashboard":
        with screen() as interactive:
            view = (False, [0, 0])
            while True:
                view = watch(db, interactive, view, 10)
    elif args.command != "status":
        if args.command == "run" and not args.argv:
            parser.error("run needs a command")
        return worker(db, args, directory)
    print(render_dashboard(db, *display_options()))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
    except (ValueError, KeyError, RuntimeError, sqlite3.Error, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"optloop: {error}")
