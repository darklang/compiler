"""Regression tests for the Herdr optimization queue and publication guards."""

import argparse
import contextlib
import io
import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import optloop as loop
import optloop_suite as suite
import optloop_integrate as pipeline
import optloop_review as review


class QueueTest(unittest.TestCase):
    def setUp(self):
        self.db = loop.database(":memory:")
        self.addCleanup(self.db.close)
        self.db.execute("UPDATE control SET mode='running'")
        self.db.executemany("INSERT INTO queue(name,dark,rust) VALUES(?,?,?)",
                            [("tinytemplate", 100, 2), ("fannkuch", 50, 5),
                             ("mandelbrot", 11, 10), ("other", 110, 2)])

    def test_compiler_work_shares_slots_rotates_and_honors_overrides(self):
        loop.register_compiler_work(self.db)
        self.db.execute("UPDATE control SET workers=3")
        one, two, three = [loop.reserve(self.db) for _ in range(3)]
        self.assertEqual((one["name"], two["name"]), ("tinytemplate", "fannkuch"))
        self.assertIn(three["name"], suite.TARGETS)
        self.assertIn("Reduce the time of the complete host test suite", loop.brief(self.db, three))
        self.assertIn("Do not add parallelism, concurrency, caching", loop.brief(self.db, three))
        self.assertNotIn("overhead vs Rust", loop.brief(self.db, three))
        self.assertIsNone(loop.reserve(self.db))
        self.assertFalse(any(r["name"] in suite.TARGETS for r in loop.pending(self.db)))
        loop.update(self.db, three, "landed", "done", "integrated")
        loop.register_compiler_work(self.db)
        self.assertEqual(loop.reserve(self.db)["name"], "mandelbrot")
        loop.update(self.db, one, "PR", "url", "review")
        self.assertEqual(loop.reserve(self.db)["name"], "other")
        loop.update(self.db, two, "PR", "url", "review")
        self.assertNotEqual(loop.reserve(self.db)["name"], three["name"])

    def test_compiler_work_without_rust_losses(self):
        self.db.execute("DELETE FROM queue")
        loop.register_compiler_work(self.db)
        loop.adjust(self.db, "skip", "suite-setup")
        loop.adjust(self.db, "prioritize", "suite-passes")
        self.assertEqual([r["name"] for r in loop.pending(self.db)], ["suite-passes", "suite-runner"])
        self.assertEqual(loop.reserve(self.db)["name"], "suite-passes")
        self.assertIsNone(loop.reserve(self.db))
        self.assertFalse(self.db.execute("SELECT * FROM scores").fetchall())

    def timings(self):
        before = dict(passed=123, total_ms=100000, e2e_logical_tests=120,
                      e2e_physical_executions=90, e2e_batch_splits=0)
        return dict(before=before, after=dict(before, total_ms=95000),
                    host="linux-arm64", phases=[])

    def test_suite_comparison_preserves_coverage_and_reports_slow_samples(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def capture(name, duration, count, cases, batch=8192, pattern=""):
                folder = root / name
                folder.mkdir(exist_ok=True)
                summary = dict(self.timings()["before"], total_ms=duration, total=123, failed=0,
                               e2e_batch_size=batch)
                passes = [dict(name="Lowering", elapsed_ms=21, invocations=count)]
                (folder / "timings.json").write_text(json.dumps(dict(summary=summary, passes=passes)))
                results = dict(mode="execution", target="linux-arm64", filter=pattern, tests=[
                    dict(name=n, status=s, source_file="case.e2e") for n, s in cases])
                (folder / "results.json").write_text(json.dumps(results))
                return folder
            base = capture("base", 100000, 99, [("L1: equal", "pass"), ("known", "fail")])
            cases = [("L2: equal", "pass"), ("known", "pass"), ("new", "pass")]
            change = suite.compare(base, capture("new", 102000, 50, cases))
            self.assertIn("100.00 → 102.00 s", suite.report(change))
            self.assertIn("21.0 / 99 → 21.0 / 50", suite.report(change))
            for invalid in [cases[1:], [("equal", "fail")] + cases[1:], [cases[0], cases[2]]]:
                with self.assertRaises(ValueError):
                    suite.compare(base, capture("new", 80000, 50, invalid))
            for opts in [dict(batch=1), dict(pattern="one")]:
                with self.assertRaises(ValueError):
                    suite.compare(base, capture("new", 80000, 50, cases, **opts))

    def test_suite_work_never_auto_approves_and_requires_the_verified_revision(self):
        loop.register_compiler_work(self.db)
        loop.adjust(self.db, "prioritize", "suite-passes")
        row = loop.reserve(self.db)
        self.db.execute("UPDATE jobs SET state='review',pr='url',verified='tree',base='base',checks='verified'")
        self.db.execute("INSERT INTO results(job,head,base,title,before,after) VALUES(1,'head','base','speed',10,8)")
        doc = dict(track={}, contract_sha256="hash", benchmarks=[dict(name="program", instructions=200)])
        info = dict(headRefOid="head", state="OPEN", isDraft=False, reviewDecision="", body="claims",
                    statusCheckRollup=[], headRefName=row["branch"], baseRefName="main")
        self.db.execute("INSERT INTO compile_times VALUES(?,?,?,?)",
                        ("head", "base", row["name"], json.dumps(self.timings())))
        with patch.object(loop, "local_discovery", return_value=True), patch.object(loop, "check_diff"), \
                patch.object(loop, "git", return_value="tree"), patch.object(loop, "main_snapshot", return_value=doc), \
                patch.object(loop, "candidate_snapshot", return_value=doc) as measured, patch.object(loop, "herdr"), \
                patch.object(pipeline, "pr_info", return_value=info), patch.object(review, "independent_review") as ai:
            def candidate():
                return pipeline.candidates(self.db)[0]
            pipeline.evaluate(self.db, Path("."), candidate(), "head", info)
            ai.assert_not_called()
            self.assertEqual(candidate()["decision"], "human")
            self.assertIn("Human verification", loop.render_dashboard(self.db, 145))
            with self.assertRaisesRegex(ValueError, "Human verification"):
                pipeline.decide(self.db, 1, "head", "approved", "Maintainer: fake", pipeline.evidence_id(info))
            self.db.execute("UPDATE assessments SET decision='approved',reason='automatic'")
            self.assertFalse(pipeline.ready(self.db, candidate()))
            with self.assertRaises(ValueError):
                pipeline.manual(self.db, 1, "old", "approved", "verified")
            pipeline.manual(self.db, 1, "head", "approved", "checked work and coverage")
            self.assertTrue(pipeline.ready(self.db, candidate()))
            info["body"] = "changed"
            self.assertFalse(pipeline.ready(self.db, candidate()))
            info["body"] = "claims"
            measured.return_value = dict(doc, benchmarks=[dict(name="program", instructions=201)])
            self.assertFalse(pipeline.ready(self.db, candidate()))
            with self.assertRaisesRegex(ValueError, "regression"):
                pipeline.manual(self.db, 1, "head", "approved", "verified")
            self.db.execute("DELETE FROM compile_times")
            with self.assertRaisesRegex(ValueError, "suite profile"):
                pipeline.manual(self.db, 1, "head", "approved", "verified")

    def test_followups_are_separate_from_human_verification(self):
        with patch.object(loop, "herdr"):
            for reason in ("Needs x64 implementation or reviewed evidence", "Patch conflict: source",
                           "Below 1% target and 0.1% suite thresholds", "Unresolved lifetime"):
                row = loop.reserve(self.db)
                self.db.execute("UPDATE jobs SET state='review',checks='verified' WHERE id=?", (row["id"],))
                self.db.execute("INSERT INTO results(job,head,title,before,after) VALUES(?,'h','title',10,9)",
                                (row["id"],))
                pipeline.decide(self.db, row["id"], "h", "human", reason, "evidence")
        review_text, followups = loop.render_dashboard(self.db, 145).split("WORKER FOLLOW-UP")
        self.assertTrue(review.worker_followup("Memory, ownership, frame or ABI change"))
        self.assertIn("Unresolved lifetime", review_text)
        self.assertNotIn("Patch conflict", review_text)
        self.assertIn("Needs x64", followups)
        self.assertIn("Patch conflict", followups)
        self.assertIn("Below 1%", followups)

    def test_compiler_discovery_publishes_verified_timings_with_equal_instructions(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.chdir(tmp):
            loop.register_compiler_work(self.db)
            loop.adjust(self.db, "prioritize", "suite-passes")
            row = loop.reserve(self.db)
            self.db.execute("UPDATE jobs SET area='compiler',base='base'")
            self.db.execute("UPDATE control SET base='base'")
            self.db.execute("INSERT INTO scores VALUES('example',100,80,200)")
            doc = dict(track={}, contract_sha256="hash", benchmarks=[dict(name="example", instructions=100)])
            def git(*args):
                if args[0] == "rev-parse":
                    return "tree" if args[1].endswith("^{tree}") else "head"
                if args[0] == "log":
                    return "[skip ci] faster"
                return ""
            logs = Path("TestResults/optloop/head")
            logs.mkdir(parents=True)
            body = logs / "body.md"
            body.write_text("## Solution\nAvoid a rescan.")
            with patch.object(loop, "git", side_effect=git), patch.object(loop, "clean_base", return_value="base"), \
                    patch.object(loop, "slot", return_value=contextlib.nullcontext()), patch.object(loop, "herdr"), \
                    patch.object(loop, "run_gates"), patch.object(loop, "measurements", return_value=doc), \
                    patch.object(loop, "main_snapshot", return_value=doc), patch.object(loop, "check_diff"), \
                    patch.object(loop, "output", return_value="url") as gh, contextlib.redirect_stdout(io.StringIO()):
                with patch.object(loop, "compare_suite", side_effect=ValueError("timing evidence")):
                    with self.assertRaisesRegex(ValueError, "timing evidence"):
                        loop.verify(self.db, row, Path("."))
                self.assertIsNone(loop.job(self.db, row["id"])["verified"])
                with patch.object(loop, "compare_suite", return_value=self.timings()):
                    loop.verify(self.db, row, Path("."))
                verified = loop.job(self.db, row["id"])
                loop.publish(self.db, verified, "title", body, None)
                self.assertIn("100.00 → 95.00 s", gh.call_args.args[-1].read_text())
                self.assertEqual(self.db.execute("SELECT rust_after FROM changes").fetchone()[0], 1.25)
                self.assertEqual(loop.job(self.db, row["id"])["state"], "review")

    def test_compile_history_keeps_latency_separate_from_runtime(self):
        name = "suite-passes"
        self.db.execute("INSERT INTO jobs(id,name,state,pr) VALUES(1,?,'review','pr/1')", (name,))
        self.db.execute("INSERT INTO compile_times VALUES(?,?,?,?)", ("head", "base", name, json.dumps(self.timings())))
        doc = dict(track={}, contract_sha256="hash", benchmarks=[dict(name="example", instructions=200)])
        info = dict(headRefOid="head", title="Reuse a map", state="OPEN", body="## Solution\nAvoid a scan.")
        with patch.object(loop, "git", return_value="base"), patch.object(loop, "snapshot", return_value=doc), \
                patch.object(loop, "comparisons", return_value=[("example", 200, 100, 400)]), \
                patch.object(loop, "herdr"):
            loop.cache_result(self.db, loop.job(self.db, 1), info)
        text = loop.render_dashboard(self.db, 125)
        self.assertIn("100.00 → 95.00 s (-5.00%)", text)
        self.assertIn("Rust 2.00000× → 2.00000×", text)
        self.assertNotIn("vs Rust  —", text)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            loop.show_job(self.db, 1)
        self.assertIn("Physical executions", out.getvalue())
        self.assertNotIn("Dark instructions", out.getvalue())

    def test_review_frees_capacity_even_with_multiple_open_prs(self):
        first = loop.reserve(self.db)
        second = loop.reserve(self.db)
        self.assertEqual((first["name"], second["name"]), ("tinytemplate", "fannkuch"))
        self.assertIsNone(loop.reserve(self.db))
        loop.update(self.db, first, "PR", "url", "review")
        third = loop.reserve(self.db)
        self.assertEqual(third["name"], "mandelbrot")
        loop.update(self.db, third, "PR", "url2", "review")
        self.assertEqual(loop.reserve(self.db)["name"], "other")
        self.assertIsNone(loop.reserve(self.db))

    def test_discovery_restarts_at_eight_without_overriding_pause(self):
        self.db.executemany("INSERT INTO jobs(name,state) VALUES(?,'review')",
                            [(f"other{i}",) for i in range(9)])
        self.assertIsNone(loop.reserve(self.db))
        self.assertIn("resumes at 8", loop.render_dashboard(self.db, 145, operations=True))
        self.db.execute("UPDATE jobs SET state='integrated' WHERE id=1")
        self.db.execute("UPDATE control SET mode='paused'")
        self.assertIsNone(loop.reserve(self.db))
        self.db.execute("UPDATE control SET mode='running'")
        row = loop.reserve(self.db)
        self.assertEqual(row["name"], "tinytemplate")
        loop.update(self.db, row, "landed", "worked", "integrated")
        self.assertEqual(loop.reserve(self.db)["name"], "tinytemplate")
        self.assertEqual(loop.reserve(self.db)["name"], "fannkuch")

    def test_park_retry_and_claims(self):
        loop.adjust(self.db, "prioritize", "other")
        row = loop.reserve(self.db)
        self.assertEqual(row["name"], "other")
        loop.update(self.db, row, "parked", "unprofitable", "parked")
        self.assertNotIn("other", [r["name"] for r in loop.pending(self.db)])
        loop.adjust(self.db, "retry", "other")
        new = loop.reserve(self.db)
        self.assertIn("unprofitable", loop.brief(self.db, new))
        loop.adjust(self.db, "skip", "tinytemplate")
        self.assertEqual(loop.reserve(self.db)["name"], "fannkuch")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute("UPDATE jobs SET area='loop' WHERE state='starting'")
        with self.assertRaises(ValueError):
            loop.adjust(self.db, "retry", new["name"])

    def test_frozen_pr_is_never_rebased_by_monitor(self):
        first, second = loop.reserve(self.db), loop.reserve(self.db)
        agents = []
        for row in (first, second):
            pane = str(row["id"])
            self.db.execute("""UPDATE jobs SET pr=?,pane=?,state='review',checks='needs rebase'
                               WHERE id=?""", ("pr" + pane, pane, row["id"]))
            agents.append(dict(pane_id=pane, name=f"opt-{pane}-{row['name']}",
                               interactive_ready=True, agent_status="idle"))
        self.db.execute("UPDATE control SET base='updated'")
        response = json.dumps(dict(state="OPEN", statusCheckRollup=[], reviewDecision="", body="", isDraft=False, headRefOid="abc"))
        with patch.object(loop, "herdr", return_value={"agents": agents}) as herdr, \
                patch.object(loop, "output", side_effect=[RuntimeError("unavailable"), response]), \
                patch.object(loop, "cache_result"):
            loop.monitor(self.db, True)
            self.assertNotIn("prompt", [call.args[1] for call in herdr.call_args_list])
        self.assertEqual(loop.job(self.db, first["id"])["state"], "review")
        self.assertEqual(loop.job(self.db, second["id"])["checks"], "waiting for CI")
        self.assertEqual(loop.reserve(self.db)["name"], "mandelbrot")

    def test_no_dispatch_during_pause_or_drain(self):
        for mode in ("paused", "draining"):
            self.db.execute("UPDATE control SET mode=?", (mode,))
            self.assertIsNone(loop.reserve(self.db))

    def test_compatible_audited_pairs(self):
        dark = dict(track={"id": loop.TRACK}, contract_sha256="hash", benchmarks=[
            dict(name=n, instructions=i) for n, i in [("win", 1), ("loss", 3), ("tie", 2)]])
        rust = dict(dark, benchmarks=[dict(r, instructions=2, output_valid=True)
                                      for r in dark["benchmarks"]])
        parity = {"benchmarks": {r["name"]: {"status": "comparable"} for r in dark["benchmarks"]}}
        self.assertEqual(list(loop.losses(dark, rust, parity)), [("loss", 3, 2)])
        with self.assertRaises(ValueError):
            list(loop.losses(dark, dict(rust, contract_sha256="other"), parity))

    def test_worker_reports_waiting_and_restores_phase_after_failure(self):
        row = loop.reserve(self.db)
        loop.update(self.db, row, "profiling", "scanning")
        def phase():
            return loop.job(self.db, row["id"])["phase"]
        def capacity():
            self.assertIn("waiting for capacity", phase())
            return True
        def run(args):
            self.assertIn("running", phase())
            return subprocess.CompletedProcess(args, 2)
        with tempfile.TemporaryDirectory() as tmp, patch.object(loop, "git", return_value=row["branch"]), \
                patch.object(loop, "capacity", side_effect=capacity), patch.object(subprocess, "run", side_effect=run):
            args = argparse.Namespace(command="run", argv=["./build"])
            self.assertEqual(loop.worker(self.db, args, Path(tmp)), 2)
            self.assertEqual(phase(), "profiling")

    def test_idle_is_not_completion(self):
        row = loop.reserve(self.db)
        self.db.execute("UPDATE jobs SET pane='p',state='active'")
        agent = dict(pane_id="p", name="opt-1-tinytemplate", agent_status="idle")
        with patch.object(loop, "herdr", return_value={"agents": [agent]}):
            loop.monitor(self.db, False)
            loop.monitor(self.db, False)
        self.assertEqual(loop.job(self.db, row["id"])["state"], "active")
        self.assertEqual(self.db.execute("SELECT count(*) FROM events").fetchone()[0], 1)

    def test_restart_does_not_duplicate_jobs(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "state"
            with contextlib.closing(loop.database(path)) as db:
                db.execute("UPDATE control SET mode='running'")
                db.execute("INSERT INTO queue(name,dark,rust) VALUES('sample',2,1)")
                self.assertIsNotNone(loop.reserve(db))
            with contextlib.closing(loop.database(path)) as db:
                self.assertIsNone(loop.reserve(db))

    def test_stale_verification_never_pushes(self):
        row = loop.reserve(self.db)
        with patch.object(loop, "clean_base", return_value=row["base"]), \
                patch.object(loop, "git", return_value="changed") as git:
            with self.assertRaises(ValueError):
                loop.publish(self.db, row, "title", "body", None)
            git.assert_called_once_with("rev-parse", "HEAD^{tree}")

    def test_protected_files_and_verified_publication(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.chdir(tmp):
            git = loop.git
            git("init", "-q", "-b", "main")
            git("config", "user.name", "Test")
            git("config", "user.email", "test@example.invalid")
            git("init", "--bare", ".git/remote")
            git("remote", "add", "origin", ".git/remote")
            counts = Path(loop.DARK)
            counts.parent.mkdir(parents=True)
            def record(count):
                counts.write_text(json.dumps({"benchmarks": [
                    {"name": "tinytemplate", "instructions": count}]}))
            record(100)
            Path(".gitignore").write_text("TestResults/\nbenchmarks/results/\n")
            git("add", ".")
            git("commit", "-m", "base")
            git("push", "origin", "main")
            row = loop.reserve(self.db)
            self.db.execute("UPDATE jobs SET area='strings'")
            git("checkout", "-b", row["branch"])
            Path("src").mkdir()
            Path("src/change").touch()
            git("add", "src")
            git("commit", "-m", "compiler")
            base = loop.clean_base()
            self.db.execute("UPDATE control SET base=?", (base,))
            self.db.execute("INSERT INTO scores VALUES('tinytemplate',100,80,200)")
            Path("benchmarks/PARITY.json").touch()
            git("add", "benchmarks")
            git("commit", "-m", "protected")
            with self.assertRaises(ValueError):
                loop.check_diff(base)
            git("revert", "--no-edit", "HEAD")
            git("commit", "--amend", "-m", "[skip ci] compiler")

            # Real Git trees and local remote, simulated host gates and GitHub.
            run = subprocess.run
            def command(args, **kwargs):
                if args[0] == "git":
                    return run(args, **kwargs)
                if args[0] == "./benchmarks/run_benchmarks.sh":
                    self.assertIn("--verify-parent", args)
                    results = Path("benchmarks/results/run")
                    results.mkdir(parents=True)
                    (results / "compiler_version.txt").write_text(git("rev-parse", "HEAD"))
                    (results / "tinytemplate_cachegrind.json").write_text(json.dumps(dict(
                        benchmark="tinytemplate", results=[dict(language="dark", instructions=80)])))
                    print("Results saved to:", results.resolve(), file=kwargs["stdout"])
                return subprocess.CompletedProcess(args, 0, stdout="test-pr")
            with patch.object(loop, "capacity", return_value=True), patch.object(loop, "herdr"), \
                    patch.object(subprocess, "run", side_effect=command), \
                    contextlib.redirect_stdout(io.StringIO()):
                loop.verify(self.db, row, Path(".git"))
                self.assertEqual(git("diff", "--name-only", base, "--", "benchmarks"), "")
                verified = loop.job(self.db, row["id"])
                self.assertIn("vs Rust 1.250× → 1.000×", verified["note"])
                self.assertIn("vs Roc 0.500× → 0.400×", verified["note"])
                loop.publish(self.db, verified, "title", "body", None)
                self.assertEqual(loop.job(self.db, row["id"])["state"], "review")
                self.assertEqual(self.db.execute("SELECT rust_after FROM changes").fetchone()[0], 1.0)
                self.assertEqual(git("rev-parse", "origin/" + row["branch"]), git("rev-parse", "HEAD"))

    def test_autostart_waits_for_interactive_codex(self):
        row = loop.reserve(self.db)
        agent = dict(pane_id="p", agent="codex", agent_status="unknown")
        ready = dict(agent, agent_status="idle", interactive_ready=True)
        with patch.object(loop.time, "sleep"), patch.object(loop, "herdr", side_effect=[
                {"agents": [agent]}, None, {"agent": ready}, None, None]) as calls:
            loop.dispatch(self.db, row, "p")
        self.assertEqual([call.args[1] for call in calls.call_args_list],
                         ["list", "wait", "get", "rename", "prompt"])
        with patch.object(loop.time, "sleep"), patch.object(loop, "herdr", return_value={
                "agents": [dict(agent, agent_status="working")]}) as calls:
            with self.assertRaises(RuntimeError):
                loop.dispatch(self.db, row, "p")
            calls.assert_called_once_with("agent", "list")

    def test_refresh_removes_wins_and_preserves_overrides(self):
        loop.adjust(self.db, "skip", "other")
        with patch.object(loop, "snapshot"), patch.object(loop, "comparisons", return_value=[]), \
                patch.object(loop, "losses",
                return_value=[("other", 10, 2), ("new", 5, 1)]):
            loop.refresh(self.db, "next")
        self.assertEqual([r["name"] for r in loop.pending(self.db)], ["new"])

    def test_dashboard_shows_all_workloads_without_changing_dispatch(self):
        names = [f"workload_{i:02}" for i in range(47)]
        self.db.executemany("INSERT INTO scores VALUES(?,?,?,?)",
                            [(n, 100, 50, 200) for n in names])
        self.db.execute("UPDATE scores SET rust=100,roc=NULL WHERE name=?", (names[0],))
        self.db.execute("INSERT INTO publications VALUES(1,unixepoch(),NULL,NULL)")
        text = loop.render_dashboard(self.db, 145)
        self.assertIn("1 opened", loop.render_dashboard(self.db, 145, operations=True))
        self.assertNotIn("Roc", text)
        self.assertIn("↑2.000×", text)
        self.assertIn("=1.000×", text)
        self.assertNotIn("\033", text)
        for name in names:
            self.assertEqual(text.count(name), 1)
        self.assertEqual(loop.pending(self.db).fetchone()["name"], "tinytemplate")
        self.assertEqual(loop.ANSI.sub("", loop.render_dashboard(self.db, 145, True)), text)

    def test_scroll_reaches_every_row_and_stays_within_the_terminal(self):
        names = [f"long_workload_{i:02}" for i in range(47)]
        self.db.executemany("INSERT INTO scores VALUES(?,?,?,?)",
                            [(n, 12345678, 12345, 2345678) for n in names])
        for width, height in [(79, 23), (42, 19), (116, 22)]:
            lines = loop.render_dashboard(self.db, width, True).splitlines()
            self.assertTrue(all(loop.cells(line) <= width for line in lines))
            seen = set()
            offset = 0
            while True:
                frame = "\n".join(lines[offset:offset + height])
                seen.update(n for n in names if n in frame)
                following = loop.scroll(offset, b"\033[6~", lines, height)
                if following == offset:
                    break
                self.assertGreater(following, offset)
                offset = following
            self.assertEqual(set(names), seen)
            self.assertEqual(offset, len(lines) - height)
            self.assertEqual(loop.scroll(0, b"G", lines, height), offset)
            self.assertEqual(loop.scroll(offset, b"\033[H", lines, height), 0)
            self.assertEqual(loop.scroll(0, b"\033[<65;10;20M", lines, height), 3)
            self.assertEqual(loop.scroll(3, b"\033[<64;10;20M", lines, height), 0)
            self.assertEqual(loop.scroll(0, b"j\033[B", lines, height), 2)
            self.assertEqual(loop.scroll(2, b"k\033[A", lines, height), 0)
            self.assertEqual(loop.scroll(2, b"", lines, height), 2)

    def test_mean_uses_all_workloads_and_requires_complete_references(self):
        scores = [("a", 100, 200, 400), ("b", 20, 10, 20)]
        self.db.executemany("INSERT INTO scores VALUES(?,?,?,?)", scores)
        frame = loop.render_dashboard(self.db, 145)
        self.assertIn("Main geometric mean   vs Rust 1.00000×", frame)
        self.db.execute("UPDATE scores SET roc=NULL WHERE name='a'")
        self.assertEqual(loop.geometric_means(self.db.execute("SELECT * FROM scores").fetchall()), (1.0, None))
        self.assertEqual(loop.geometric_means([]), (None, None))

    def test_history_keeps_each_revision_and_restores_merged_results(self):
        row = loop.reserve(self.db)
        loop.update(self.db, row, "merged", "url", "merged")
        self.db.execute("INSERT INTO results VALUES(1,'first','base','title','',100,25,200,400)")
        scores = [(row["name"], 100, 200, 400), ("other", 20, 10, 20)]
        candidate = dict(benchmarks=[dict(name="other", instructions=20),
                                     dict(name=row["name"], instructions=25)])
        with patch.object(loop, "snapshot", return_value=candidate), \
                patch.object(loop, "comparisons", return_value=scores):
            loop.backfill_means(self.db)
            loop.backfill_means(self.db)
        candidate["benchmarks"][0]["instructions"] = 5
        for _ in range(2):
            loop.record_means(self.db, row, "second", "base", scores, candidate, row["updated"] + 1)
        frame = loop.render_dashboard(self.db, 145)
        self.assertEqual(frame.count("Rust 1.00000× → 0.50000×"), 1)
        self.assertLess(frame.index("→ 0.25000×"), frame.index("→ 0.50000×"))
        self.assertIn("Rust 1.00000× → 0.50000×", frame)
        self.assertNotIn("Roc", frame)
        self.assertAlmostEqual(self.db.execute("SELECT roc_after FROM changes WHERE head='second'").fetchone()[0], 0.125)
        lines = frame.splitlines()
        self.assertIn("PR HISTORY", lines[loop.scroll(0, b"h", lines, 3)])
        self.assertEqual(self.db.execute("SELECT count(*) FROM events WHERE message LIKE "
                                         "'%geometric mean%'").fetchone()[0], 2)
        with self.assertRaises(ValueError):
            loop.record_means(self.db, row, "bad", "base", scores, dict(benchmarks=[]), 0)

    def test_worker_description_and_pr_result_survive_reverification(self):
        row = loop.reserve(self.db)
        claim = argparse.Namespace(command="claim", area="fusion", description="Fuse adjacent loops.")
        with patch.object(loop, "git", return_value=row["branch"]):
            loop.worker(self.db, claim, Path("."))
        loop.update(self.db, row, "testing", "Doing tests")
        self.assertIn(claim.description, loop.render_dashboard(self.db, 145))
        self.db.execute("UPDATE jobs SET pr='https://github.com/darklang/compiler/pull/42'")
        info = dict(title="Remove repeated passes", state="OPEN", headRefOid="published",
                    body="## Solution\n\nRead each element once.\n\n## Verification\nNot a description.")
        base = dict(track={}, contract_sha256="hash", benchmarks=[dict(name=row["name"], instructions=100)])
        head = dict(base, benchmarks=[dict(name=row["name"], instructions=75)])
        with patch.object(loop, "git", return_value="previous"), patch.object(loop, "herdr") as herdr, \
                patch.object(loop, "snapshot", side_effect=[base, {}, head]), \
                patch.object(loop, "comparisons", return_value=[(row["name"], 100, 80, 150)]):
            loop.cache_result(self.db, row, info)
            loop.cache_result(self.db, row, info)
            self.assertEqual(herdr.call_count, 1)
        self.db.execute("UPDATE control SET base='new-main'")
        loop.update(self.db, row, "verifying", "./build --ai")
        frame = loop.render_dashboard(self.db, 145)
        for text in ("OPT 1", "#42", claim.description, "-25.00%", "1.250× → 0.938×"):
            self.assertIn(text, frame)
        with contextlib.redirect_stdout(io.StringIO()) as stream:
            loop.show_job(self.db, row["id"])
        self.assertIn("Read each element once.", stream.getvalue())
        self.assertIn("1.25000× → 0.93750×", stream.getvalue())
        self.assertNotIn("Not a description", stream.getvalue())

    def test_dashboard_separates_operations_and_spaces_optimizations(self):
        for _ in range(2):
            row = loop.reserve(self.db)
            loop.update(self.db, row, "testing", "Reduce moves")
        loop.event(self.db, None, "Batch result · Rust 1.40× → 1.30×   Roc 0.8× → 0.7×")
        overview = loop.render_dashboard(self.db, 145)
        ops = loop.render_dashboard(self.db, 145, operations=True)
        self.assertIn("Reduce moves\n\n  OPT 2", overview)
        self.assertNotIn("ACTIVITY", overview)
        self.assertIn("ACTIVITY", ops)
        self.assertIn("Batch result", ops)
        self.assertNotIn("Roc", overview + ops)
        self.assertNotIn("show ID", overview + ops)

    def test_admission_boundaries(self):
        self.assertIsNone(review.performance({"x": 100}, {"x": 99}, "x"))
        before = {"x": 10000, "y": 10000}
        self.assertIsNone(review.performance(before, {"x": 9999, "y": 9950}, "x"))
        self.assertEqual(review.performance(before, {"x": 9999, "y": 10000}, "x")[0], "human")
        self.assertEqual(review.performance(before, {"x": 5000, "y": 10001}, "x")[0], "rejected")
        with self.assertRaises(ValueError):
            review.performance(before, {"x": 4000}, "x")
        paths = ["src/backend/arm64/Peephole.ml", "test/check.e2e"]
        self.assertIn("x64", review.risk(paths))
        self.assertIsNone(review.risk(paths + ["src/backend/x64/X64Blocks.ml"]))
        self.assertIn("ownership", review.risk(["src/memory/Alloc.ml", "test/case"]))
        report = dict(head="abc", decision="approved", reason="safe", both_targets=True,
                      target_evidence="shared pass", general=True, boundary_tests=True,
                      low_risk=True, pass_timed=True, compile_time_evidence="10 to 10.5 ms",
                      worst_compile_change_percent=5)
        self.assertEqual(review.verdict(report, "abc")[0], "approved")
        for change in (dict(worst_compile_change_percent=5.1), dict(pass_timed=False),
                       dict(both_targets=False), dict(general=False), dict(low_risk=False)):
            self.assertEqual(review.verdict(dict(report, **change), "abc")[0], "human")
        with self.assertRaises(ValueError):
            review.verdict(report, "other")

    def test_ci_requires_real_success(self):
        info = dict(state="OPEN", isDraft=False, reviewDecision="", statusCheckRollup=[])
        self.assertFalse(review.ci_ready(info))
        self.assertTrue(review.ci_ready(info, local_discovery=True))
        info["statusCheckRollup"].append(dict(context="ci/circleci: test", state="SUCCESS"))
        self.assertTrue(review.ci_ready(info))
        self.assertFalse(review.ci_ready(dict(info, reviewDecision="CHANGES_REQUESTED")))
        self.assertFalse(review.ci_ready(dict(info, isDraft=True)))
        info["statusCheckRollup"].append(dict(context="ci/circleci: test-x64", state="PENDING"))
        self.assertFalse(review.ci_ready(info))

    def test_revision_specific_approval_and_batch_isolation(self):
        with patch.object(loop, "herdr"):
            for head in ("a", "b"):
                row = loop.reserve(self.db)
                self.db.execute("UPDATE jobs SET state='review',pr='url' WHERE id=?", (row["id"],))
                self.db.execute("INSERT INTO results(job,head) VALUES(?,?)", (row["id"], head))
                pipeline.decide(self.db, row["id"], head, "approved", "reviewed", "evidence")
            rows = pipeline.candidates(self.db)
            batch = pipeline.create_batch(self.db, rows, "parent")
            pipeline.split(self.db, batch, rows, "regression")
            self.assertEqual(self.db.execute("SELECT count(*) FROM batches WHERE state='queued'").fetchone()[0], 2)
            self.db.execute("UPDATE results SET head='new' WHERE job=1")
            self.assertIsNone(pipeline.candidates(self.db)[0]["decision"])
            self.assertEqual(len(pipeline.batch_rows(self.db, batch)), 1)
            with self.assertRaises(ValueError):
                pipeline.decide(self.db, 1, "a", "approved", "stale", "evidence")
            part = self.db.execute("SELECT * FROM batches ORDER BY id DESC LIMIT 1").fetchone()
            pipeline.split(self.db, part, rows[1:], "test failed")
            self.assertEqual(pipeline.candidates(self.db)[1]["decision"], "human")

    def test_only_the_batch_refreshes_and_a_merge_retires_its_pinned_members(self):
        row = loop.reserve(self.db)
        self.db.execute("UPDATE jobs SET state='review',pr='url' WHERE id=?", (row["id"],))
        self.db.execute("INSERT INTO results(job,head) VALUES(?,?)", (row["id"], "candidate"))
        with patch.object(loop, "herdr"):
            pipeline.decide(self.db, row["id"], "candidate", "approved", "reviewed", "evidence")
            batch = pipeline.create_batch(self.db, pipeline.candidates(self.db), "old")
            self.db.execute("UPDATE batches SET state='published',head='combined',pr='batch'")
            batch = self.db.execute("SELECT * FROM batches").fetchone()
            info = dict(headRefOid="combined", state="OPEN", reviewDecision="", isDraft=False)
            with patch.object(pipeline, "pr_info", return_value=info):
                pipeline.refresh_batch(self.db, batch)
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "queued")
            self.assertEqual(loop.backlog(self.db), 1)
            self.assertEqual(loop.result(self.db, row["id"])["head"], "candidate")
            with patch.object(pipeline, "pr_info", return_value=dict(info, state="MERGED")):
                pipeline.refresh_batch(self.db, batch)
            self.assertEqual(loop.backlog(self.db), 0)
            self.assertEqual(loop.job(self.db, row["id"])["state"], "integrated")
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "merged")

    def test_review_eligibility_lost_on_edited_evidence_or_head(self):
        info = dict(headRefOid="a", state="OPEN", isDraft=False, reviewDecision="", body="old",
                    statusCheckRollup=[dict(context="ci/circleci: test", state="SUCCESS")])
        row = dict(head="a", pr="url", base="base", evidence=pipeline.evidence_id(info))
        for change in (dict(body="new"), dict(headRefOid="b"), dict(state="CLOSED")):
            with patch.object(pipeline, "pr_info", return_value=dict(info, **change)):
                self.assertFalse(pipeline.ready(self.db, row))

    def test_apply_only_reviewed_sources_and_tests(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.chdir(tmp):
            git = loop.git
            git("init", "-q", "-b", "main")
            for path in ("src/a", "test/a", loop.DARK):
                Path(path).parent.mkdir(parents=True, exist_ok=True)
                Path(path).write_text("parent")
            git("add", ".")
            pipeline.commit("base")
            base = git("rev-parse", "HEAD")
            git("checkout", "-b", "discovery")
            for path in ("src/a", "test/a", loop.DARK):
                Path(path).write_text("candidate")
            git("add", ".")
            pipeline.commit("candidate")
            head = git("rev-parse", "HEAD")
            git("checkout", "main")
            pipeline.apply_candidate(dict(name="x", pr="url", base=base, head=head))
            self.assertEqual(Path(loop.DARK).read_text(), "parent")
            self.assertEqual(Path("src/a").read_text(), "candidate")
            self.assertEqual(Path("test/a").read_text(), "candidate")
            self.assertEqual(git("rev-parse", "discovery"), head)

    def test_batch_keeps_each_win_in_one_commit_per_step(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.chdir(tmp):
            git = loop.git
            git("init", "-q", "-b", "main")
            path = Path(loop.DARK)
            path.parent.mkdir(parents=True)
            def record(count, source):
                data = dict(track={}, contract_sha256="hash", compiler=dict(commit=source),
                            benchmarks=[dict(name="example", instructions=count)])
                path.write_text(json.dumps(data))
                return data
            record(120, "outdated")
            git("add", ".")
            pipeline.commit("base")
            base = git("rev-parse", "HEAD")
            # Main already improved 120 to 100. Only 100 to 80 belongs to the first step.
            self.db.execute("UPDATE control SET base=?", (base,))
            fresh = loop.snapshot(base, loop.DARK)
            fresh["benchmarks"][0]["instructions"] = 100
            with patch.object(loop, "run_gates"), patch.object(loop, "measurements", return_value=fresh), \
                    patch.object(loop, "RUST", loop.DARK), patch.object(loop, "losses", return_value=[]), \
                    patch.object(loop, "comparisons", return_value=[("example", 100, 50, 100)]), \
                    patch.object(loop, "snapshot", return_value=fresh):
                pipeline.measure_main(self.db, base, Path("."), None)
            self.assertEqual(loop.counts(loop.main_snapshot(self.db, base))["example"], 100)
            self.assertEqual(loop.instructions(base, "example"), 120)
            for key, count in enumerate([80, 72], 1):
                Path("src").mkdir(exist_ok=True)
                Path("src/example").write_text(str(count))
                git("add", "src")
                pipeline.commit("change")
                source = git("rev-parse", "HEAD")
                self.db.execute("INSERT INTO results(job,title) VALUES(?,?)", (key, "[skip ci] example"))
                row = dict(id=key, name="example", pr="url", head="original")
                data = record(count, source)
                with patch.object(loop, "run_gates"), patch.object(loop, "measurements", return_value=data), \
                        patch.object(loop, "comparisons", side_effect=lambda _, doc, rust: [
                            ("example", loop.counts(doc)["example"], 50, 100)]), \
                        patch.object(loop, "RUST", loop.DARK):
                    report = pipeline.record_step(self.db, dict(id=1), row, Path("."), None, key == 2, base)
                self.assertIn("100 → 80" if key == 1 else "80 → 72", report)
                self.assertEqual(git("rev-list", "--count", base + "..HEAD"), str(key))
                self.assertEqual(loop.instructions("HEAD", "example"), count)
                self.assertEqual(git("show", "HEAD:src/example"), str(count))
                self.assertNotIn("[skip ci]", git("log", "-1", "--format=%s"))
                self.assertEqual(git("rev-parse", "refs/optloop/measured/" + source), source)
            self.assertIn("(-10.00%)", report)

            # A compiler-only improvement keeps the prior snapshot, but has its own measured commit.
            Path("src/example").write_text("faster compiler")
            git("add", "src")
            pipeline.commit("speed")
            row = dict(id=3, name="suite-passes", pr="url", head="speed")
            self.db.execute("INSERT INTO results(job,title) VALUES(3,'[skip ci] compiler speed')")
            with patch.object(loop, "run_gates"), patch.object(loop, "measurements", return_value=data), \
                    patch.object(loop, "comparisons", return_value=[("example", 72, 50, 100)]), \
                    patch.object(loop, "RUST", loop.DARK), patch.object(loop, "compare_suite", return_value=self.timings()):
                report = pipeline.record_step(self.db, dict(id=1), row, Path("."), None, True, base)
            self.assertIn("100.00 → 95.00 s", report)
            self.assertIn("100.00 → 95.00 s", git("log", "-1", "--format=%B"))
            self.assertEqual(loop.instructions("HEAD", "example"), 72)

    def ordinary_info(self, **changes):
        return dict(number=42, state="OPEN", baseRefName="main",
                    headRefName="maintenance", headRefOid="one", title="Fix parsing",
                    url="https://github.com/darklang/compiler/pull/42", isDraft=False,
                    reviewDecision="", statusCheckRollup=[dict(context="ci/circleci: test", state="SUCCESS")]) | changes

    def test_enqueue_current_branch_requires_clean_published_head(self):
        info = self.ordinary_info()
        with patch.object(pipeline, "ordinary_info", return_value=info) as lookup, patch.object(loop, "git") as git:
            for answers in [("main",), ("",), ("maintenance", "dirty"), ("maintenance", "", "older")]:
                git.side_effect = answers
                with self.assertRaises(ValueError):
                    pipeline.enqueue(self.db)
                self.assertEqual(self.db.execute("SELECT COUNT(*) FROM train").fetchone()[0], 0)
            git.side_effect = ["maintenance", "", "one"]
            self.assertIn("#42 at one", pipeline.enqueue(self.db))
            lookup.assert_called_with("maintenance")
            self.assertEqual(loop.backlog(self.db), 0)

    def test_explicit_enqueue_is_approval_only_for_that_revision(self):
        info = self.ordinary_info()
        with patch.object(pipeline, "ordinary_info", return_value=info) as lookup, patch.object(loop, "herdr"):
            pipeline.refresh_train(self.db)
            lookup.assert_not_called()
            pipeline.enqueue(self.db, 42)
            for change in (dict(isDraft=True), dict(reviewDecision="CHANGES_REQUESTED"),
                           dict(statusCheckRollup=[]), dict(statusCheckRollup=[dict(state="FAILURE")])):
                lookup.return_value = info | change
                pipeline.refresh_train(self.db)
                self.assertFalse(pipeline.ordinary_candidates(self.db))
            lookup.return_value = info
            pipeline.refresh_train(self.db)
            row, = pipeline.ordinary_candidates(self.db)
            self.assertTrue(pipeline.ready(self.db, row))
            self.assertIn("#42   Queued", loop.render_dashboard(self.db, 145))
            batch = pipeline.create_batch(self.db, [row], "base")
            info["headRefOid"] = "two"
            self.assertFalse(pipeline.ready(self.db, row))
            pipeline.refresh_train(self.db)
            self.assertFalse(pipeline.batch_rows(self.db, batch))
            self.assertIn("enqueue again", loop.render_dashboard(self.db, 145))
            pipeline.enqueue(self.db, 42)
            pipeline.refresh_train(self.db)
            self.assertFalse(pipeline.batch_rows(self.db, batch))
            new, = pipeline.ordinary_candidates(self.db)
            self.assertEqual(new["head"], "two")
            self.db.execute("DELETE FROM train WHERE number=42")
            self.assertFalse(pipeline.ready(self.db, new))

    def published_batch(self):
        self.db.execute("UPDATE control SET base='base'")
        with patch.object(pipeline, "ordinary_info", return_value=self.ordinary_info()):
            pipeline.enqueue(self.db, 42)
            pipeline.refresh_train(self.db)
        pipeline.create_batch(self.db, pipeline.ordinary_candidates(self.db), "base")
        url = "https://github.com/darklang/compiler/pull/59"
        self.db.execute("UPDATE batches SET state='published',head='tested',pr=?", (url,))
        batch = self.db.execute("SELECT * FROM batches").fetchone()
        info = self.ordinary_info(number=59, url=url, headRefName="opt/integration-1", headRefOid="tested",
                                  baseRefOid="base", isCrossRepository=False, mergeStateStatus="CLEAN",
                                  mergeable="MERGEABLE", latestReviews=[])
        return batch, info

    def test_auto_merge_uses_exact_integration_head_and_keeps_history(self):
        batch, info = self.published_batch()
        with patch.object(pipeline, "pr_info", return_value=info), \
                patch.object(pipeline, "ordinary_info", return_value=self.ordinary_info()), \
                patch.object(loop, "fetch", side_effect=["base", "landed"]), patch.object(loop, "refresh") as refresh, \
                patch.object(loop, "herdr"), patch.object(loop, "output", return_value='{"merged":true}') as api:
            pipeline.refresh_batch(self.db, batch)
            api.assert_called_once_with("gh", "api", "--method", "PUT",
                "repos/darklang/compiler/pulls/59/merge", "-f", "merge_method=merge", "-f", "sha=tested")
            refresh.assert_called_once_with(self.db, "landed")
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "merged")
            self.assertEqual(self.db.execute("SELECT state FROM train").fetchone()[0], "integrated")

    def test_auto_merge_waits_for_current_clean_approved_batch(self):
        batch, info = self.published_batch()
        cases = [dict(headRefOid="unverified"), dict(headRefName="other"), dict(baseRefName="other"),
                 dict(isCrossRepository=True), dict(number=60), dict(baseRefOid="advanced"),
                 dict(isDraft=True), dict(reviewDecision="CHANGES_REQUESTED"), dict(reviewDecision="REVIEW_REQUIRED"),
                 dict(latestReviews=[dict(state="CHANGES_REQUESTED")]), dict(mergeStateStatus="BLOCKED"),
                 dict(mergeable="UNKNOWN"), dict(statusCheckRollup=[]),
                 dict(statusCheckRollup=[dict(context="ci/circleci: test", state="FAILURE")]),
                 dict(statusCheckRollup=info["statusCheckRollup"] + [
                     dict(context="ci/circleci: test-x64", state="PENDING")])]
        with patch.object(loop, "herdr"), patch.object(loop, "output") as api, \
                patch.object(loop, "fetch", return_value="base"), patch.object(pipeline, "ready", return_value=True):
            for change in cases:
                with self.subTest(change=change), patch.object(pipeline, "pr_info", return_value=info | change):
                    pipeline.refresh_batch(self.db, batch)
                    api.assert_not_called()
            self.db.execute("UPDATE control SET mode='paused'")
            with patch.object(pipeline, "pr_info", return_value=info):
                pipeline.refresh_batch(self.db, batch)
                api.assert_not_called()

    def test_auto_merge_rechecks_approval_and_base_after_ci(self):
        batch, info = self.published_batch()
        with patch.object(loop, "herdr"), patch.object(loop, "output") as api, \
                patch.object(pipeline, "pr_info", return_value=info), \
                patch.object(pipeline, "ordinary_info", return_value=self.ordinary_info()) as source, \
                patch.object(loop, "fetch", return_value="advanced"):
            pipeline.refresh_batch(self.db, batch)
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "queued")
            self.db.execute("UPDATE batches SET state='published'")
            source.return_value = self.ordinary_info(headRefOid="new")
            pipeline.refresh_batch(self.db, batch)
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "held")
            api.assert_not_called()

    def test_declined_merge_never_retires_members(self):
        batch, info = self.published_batch()
        with patch.object(pipeline, "pr_info", return_value=info), patch.object(loop, "herdr"), \
                patch.object(loop, "fetch", return_value="base"), patch.object(pipeline, "ready", return_value=True), \
                patch.object(loop, "output", return_value='{"merged":false,"message":"blocked"}'):
            pipeline.refresh_batch(self.db, batch)
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "held")
            self.assertEqual(self.db.execute("SELECT state FROM train").fetchone()[0], "eligible")

    def test_ordinary_pr_joins_approved_optimizations_and_retires_on_merge(self):
        row = loop.reserve(self.db)
        self.db.execute("UPDATE jobs SET state='review',pr='url',checks='verified' WHERE id=?", (row["id"],))
        self.db.execute("INSERT INTO results VALUES(1,'candidate','base','title','',100,25,200,400)")
        with patch.object(loop, "herdr"), patch.object(pipeline, "ordinary_info", return_value=self.ordinary_info()):
            pipeline.decide(self.db, row["id"], "candidate", "approved", "reviewed", "evidence")
            pipeline.enqueue(self.db, 42)
            pipeline.refresh_train(self.db)
            with tempfile.TemporaryDirectory() as tmp, patch.object(pipeline, "integrate") as integrate:
                pipeline.process(self.db, Path(tmp))
                integrate.assert_called_once()
                batch = integrate.call_args.args[-1]
            self.assertEqual([r["head"] for r in pipeline.batch_rows(self.db, batch)], ["one", "candidate"])
            self.assertIn("#42, OPT 1", loop.render_dashboard(self.db, 145))
            with patch.object(pipeline, "pr_info", return_value=dict(headRefOid="combined", state="MERGED")):
                pipeline.refresh_batch(self.db, dict(batch, head="combined", pr="integration", summary="measured"))
            self.assertFalse(pipeline.ordinary_candidates(self.db))
            self.assertEqual(loop.job(self.db, row["id"])["state"], "integrated")
            self.assertEqual(self.db.execute("SELECT state FROM train").fetchone()[0], "integrated")

    def test_ordinary_merge_preserves_authorship_and_accepts_equal_counts(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.chdir(tmp):
            git = loop.git
            git("init", "-q", "-b", "main")
            path = Path(loop.DARK)
            path.parent.mkdir(parents=True)
            data = dict(track={}, contract_sha256="hash", compiler=dict(commit="old"),
                        benchmarks=[dict(name="example", instructions=100)])
            path.write_text(json.dumps(data))
            git("add", ".")
            pipeline.commit("base")
            git("checkout", "-b", "maintenance")
            Path("README.md").write_text("Approved documentation")
            git("add", ".")
            git("-c", "user.name=Writer", "-c", "user.email=writer@example.org", "commit", "-m", "docs")
            approved = git("rev-parse", "HEAD")
            git("remote", "add", "origin", ".")
            git("update-ref", "refs/pull/42/head", approved)
            git("checkout", "main")
            Path("unrelated").write_text("Keep me")
            git("add", ".")
            pipeline.commit("main advanced")
            base = git("rev-parse", "HEAD")
            git("checkout", "--detach", base)
            with patch.object(pipeline, "ordinary_info", return_value=self.ordinary_info(headRefOid=approved)):
                pipeline.enqueue(self.db, 42)
                pipeline.refresh_train(self.db)
                row, = pipeline.ordinary_candidates(self.db)
                with self.assertRaisesRegex(ValueError, "changed"):
                    pipeline.apply_candidate(dict(row, head="wrong"))
                self.assertEqual(git("rev-parse", "HEAD"), base)
                pipeline.apply_candidate(row)
                with patch.object(loop, "run_gates"), patch.object(loop, "measurements", return_value=data), \
                        patch.object(loop, "comparisons", return_value=[("example", 100, 50, 100)]), \
                        patch.object(loop, "RUST", loop.DARK):
                    report = pipeline.record_step(self.db, dict(id=1), row, Path("."), None, True, base)
                self.assertIn("Unchanged instructions", report)
                self.assertEqual(git("rev-parse", "HEAD^1"), base)
                self.assertEqual(git("rev-parse", "HEAD^2"), approved)
                self.assertEqual(git("log", "-1", "--format=%an", "HEAD^2"), "Writer")
                self.assertEqual(git("rev-parse", "maintenance"), approved)
                self.assertEqual(git("diff", "--name-only", base, "HEAD"), "README.md")
                self.assertEqual(Path("unrelated").read_text(), "Keep me")

    def test_withdrawal_prevents_publication_and_holds_a_published_batch(self):
        with patch.object(pipeline, "ordinary_info", return_value=self.ordinary_info()), \
                patch.object(loop, "herdr"), tempfile.TemporaryDirectory() as tmp:
            pipeline.enqueue(self.db, 42)
            pipeline.refresh_train(self.db)
            rows = pipeline.ordinary_candidates(self.db)
            batch = pipeline.create_batch(self.db, rows, "base")
            self.db.execute("DELETE FROM train WHERE number=42")
            with patch.object(loop, "git", return_value="") as git, patch.object(loop, "output") as output:
                pipeline.publish_batch(self.db, batch, "base", rows, Path(tmp), "equal", "example")
                output.assert_not_called()
                self.assertNotIn("push", [call.args[0] for call in git.call_args_list])
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "cancelled")
            self.db.execute("UPDATE batches SET state='published',head='combined',pr='integration'")
            published = self.db.execute("SELECT * FROM batches").fetchone()
            with patch.object(pipeline, "pr_info", return_value=dict(headRefOid="combined", state="OPEN")):
                pipeline.refresh_batch(self.db, published)
            self.assertEqual(self.db.execute("SELECT state FROM batches").fetchone()[0], "held")

    def test_discovery_cannot_enter_ordinary_merge_queue(self):
        info = dict(state="OPEN", baseRefName="main", headRefName="opt/4-foo")
        with patch.object(pipeline, "ordinary_info", return_value=info):
            with self.assertRaises(ValueError):
                pipeline.enqueue(self.db, 42)

    def test_ci_failure_then_merge(self):
        row = loop.reserve(self.db)
        loop.update(self.db, row, "PR", "url", "review")
        row = loop.job(self.db, row["id"])
        info = dict(state="OPEN", body="", headRefOid="head", statusCheckRollup=[{"conclusion": "FAILURE"}])
        with patch.object(loop, "herdr"), patch.object(loop, "cache_result"), \
                patch.object(loop, "output", side_effect=[
                json.dumps(info), json.dumps({"state": "MERGED"})]):
            loop.check_pr(self.db, row)
            self.assertEqual(loop.job(self.db, row["id"])["checks"], "CI failed")
            loop.check_pr(self.db, row)
            self.assertEqual(loop.job(self.db, row["id"])["state"], "merged")


if __name__ == "__main__":
    unittest.main()
