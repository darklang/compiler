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

    def test_capacity_and_review_limit(self):
        first = loop.reserve(self.db)
        second = loop.reserve(self.db)
        self.assertEqual((first["name"], second["name"]), ("tinytemplate", "fannkuch"))
        self.assertIsNone(loop.reserve(self.db))
        loop.update(self.db, first, "PR", "url", "review")
        third = loop.reserve(self.db)
        self.assertEqual(third["name"], "mandelbrot")
        loop.update(self.db, third, "PR", "url2", "review")
        self.assertIsNone(loop.reserve(self.db))
        loop.update(self.db, first, "merged", "url", "merged")
        self.assertEqual(loop.reserve(self.db)["name"], "other")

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
                loop.publish(self.db, verified, "title", "body", None)
                self.assertEqual(loop.job(self.db, row["id"])["state"], "review")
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
        with patch.object(loop, "snapshot"), patch.object(loop, "losses",
                return_value=[("other", 10, 2), ("new", 5, 1)]):
            loop.refresh(self.db, "next")
        self.assertEqual([r["name"] for r in loop.pending(self.db)], ["new"])

    def test_ci_failure_then_merge(self):
        row = loop.reserve(self.db)
        loop.update(self.db, row, "PR", "url", "review")
        info = dict(state="OPEN", statusCheckRollup=[{"conclusion": "FAILURE"}])
        with patch.object(loop, "herdr"), patch.object(loop, "output", side_effect=[
                json.dumps(info), json.dumps({"state": "MERGED"})]):
            loop.check_pr(self.db, row, {})
            self.assertEqual(loop.job(self.db, row["id"])["checks"], "CI failed")
            loop.check_pr(self.db, row, {})
            self.assertEqual(loop.job(self.db, row["id"])["state"], "merged")


if __name__ == "__main__":
    unittest.main()
