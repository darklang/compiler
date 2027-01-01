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


class QueueTest(unittest.TestCase):
    def setUp(self):
        self.db = loop.database(":memory:")
        self.addCleanup(self.db.close)
        self.db.execute("UPDATE control SET mode='running'")
        self.db.executemany("INSERT INTO queue(name,dark,rust) VALUES(?,?,?)",
                            [("tinytemplate", 100, 2), ("fannkuch", 50, 5),
                             ("mandelbrot", 11, 10), ("other", 110, 2)])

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

    def test_rebases_leave_room_for_new_investigations(self):
        first = loop.reserve(self.db)
        self.db.execute("UPDATE jobs SET pr='url' WHERE id=?", (first["id"],))
        self.assertFalse(loop.can_rebase(self.db))
        self.assertEqual(loop.reserve(self.db)["name"], "fannkuch")
        self.assertFalse(loop.can_rebase(self.db))
        self.db.execute("UPDATE control SET workers=3")
        self.assertTrue(loop.can_rebase(self.db))
        self.db.execute("UPDATE control SET mode='paused'")
        self.assertFalse(loop.can_rebase(self.db))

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

    def test_failed_pr_lookup_does_not_block_another_rebase_or_new_work(self):
        first, second = loop.reserve(self.db), loop.reserve(self.db)
        agents = []
        for row in (first, second):
            pane = str(row["id"])
            self.db.execute("""UPDATE jobs SET pr=?,pane=?,state='review',checks='needs rebase'
                               WHERE id=?""", ("pr" + pane, pane, row["id"]))
            agents.append(dict(pane_id=pane, name=f"opt-{pane}-{row['name']}",
                               interactive_ready=True, agent_status="idle"))
        self.db.execute("UPDATE control SET base='updated'")
        response = json.dumps(dict(state="OPEN", statusCheckRollup=[], reviewDecision=""))
        with patch.object(loop, "herdr", return_value={"agents": agents}), \
                patch.object(loop, "output", side_effect=[RuntimeError("unavailable"), response]), \
                patch.object(loop, "cache_result"):
            loop.monitor(self.db, False)
        self.assertEqual(loop.job(self.db, first["id"])["state"], "review")
        self.assertEqual(loop.job(self.db, second["id"])["phase"], "syncing")
        self.assertEqual(loop.reserve(self.db)["name"], "mandelbrot")
        self.assertIsNone(loop.reserve(self.db))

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
            Path(".gitignore").write_text("TestResults/\n")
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

            # Real Git trees and local remote, simulated host gates and GitHub.
            run = subprocess.run
            def command(args, **kwargs):
                if args[0] == "git":
                    return run(args, **kwargs)
                if tuple(args) == ("./benchmarks/run_benchmarks.sh", "full"):
                    record(80)
                return subprocess.CompletedProcess(args, 0, stdout="test-pr")
            with patch.object(loop, "capacity", return_value=True), patch.object(loop, "herdr"), \
                    patch.object(subprocess, "run", side_effect=command), \
                    contextlib.redirect_stdout(io.StringIO()):
                loop.verify(self.db, row, Path(".git"))
                git("commit", "-am", "record")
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
        self.assertIn("1 opened", text)
        self.assertIn("Roc 46/46", text)
        self.assertIn("↑2.000×", text)
        self.assertIn("↓0.500×", text)
        self.assertIn("=1.000×", text)
        self.assertIn("—", text)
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
        self.assertIn("Main geometric mean   vs Rust 1.00000×   vs Roc 0.50000×", frame)
        self.db.execute("UPDATE scores SET roc=NULL WHERE name='a'")
        self.assertIn("vs Rust 1.00000×   vs Roc —", loop.render_dashboard(self.db, 145))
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
        self.assertEqual(frame.count("base → first"), 1)
        self.assertLess(frame.index("base → second"), frame.index("base → first"))
        self.assertIn("Rust 1.00000× → 0.50000×", frame)
        self.assertIn("Roc 0.50000× → 0.12500×", frame)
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
        for text in ("OPT 1", "PR #42", claim.description, "Read each element once.", "-25.00%",
                     "1.250× → 0.938×", "0.667× → 0.500×", "base previous"):
            self.assertIn(text, frame)
        with contextlib.redirect_stdout(io.StringIO()) as stream:
            loop.show_job(self.db, row["id"])
        self.assertIn("Read each element once.", stream.getvalue())
        self.assertIn("1.25000× → 0.93750×", stream.getvalue())
        self.assertNotIn("Not a description", stream.getvalue())

    def test_ci_failure_then_merge(self):
        row = loop.reserve(self.db)
        loop.update(self.db, row, "PR", "url", "review")
        row = loop.job(self.db, row["id"])
        info = dict(state="OPEN", statusCheckRollup=[{"conclusion": "FAILURE"}])
        with patch.object(loop, "herdr"), patch.object(loop, "cache_result"), \
                patch.object(loop, "output", side_effect=[
                json.dumps(info), json.dumps({"state": "MERGED"})]):
            loop.check_pr(self.db, row, {})
            self.assertEqual(loop.job(self.db, row["id"])["checks"], "CI failed")
            loop.check_pr(self.db, row, {})
            self.assertEqual(loop.job(self.db, row["id"])["state"], "merged")


if __name__ == "__main__":
    unittest.main()
