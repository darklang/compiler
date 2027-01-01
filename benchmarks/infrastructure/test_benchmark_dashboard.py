"""Exercise the dashboard against local main history without a network or compiler."""

import json
import subprocess
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

from benchmark_dashboard import (
    BASELINE, MAIN, Dashboard, Result, Win, categories, read_main, recent_wins, start_fetch, table,
)
from reference_snapshots import save_reference
from test_reference_maintenance import fixture, reference


class DashboardTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name)
        self.git("init", "-q")
        self.git("config", "user.email", "bench@example.org")
        self.git("config", "user.name", "Benchmark tests")
        root = self.repo / "benchmarks"
        fixture(root)
        save_reference(root, reference(root, "rust"))
        self.snapshot = self.repo / BASELINE
        self.commit("First measurements")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, text=True).strip()

    def commit(self, title, counts=None, reset=False):
        if counts:
            document = json.loads(self.snapshot.read_text())
            for row, count in zip(document["benchmarks"], counts):
                row["instructions"] = count
            if reset:
                document["contract_sha256"] = "b" * 64
            self.snapshot.write_text(json.dumps(document))
        self.git("add", ".")
        self.git("commit", "-qm", title)
        self.git("update-ref", MAIN, "HEAD")

    def test_reads_pinned_main_and_suppresses_missing_and_stale_references(self):
        data = read_main(self.repo, None)
        self.assertEqual(data.results, [
            Result("alpha", 200, 100, None, "micro", True),
            Result("beta", 300, 100, None, "micro", True),
        ])
        source = self.repo / "benchmarks/problems/micro/alpha/rust/main.rs"
        source.write_text("changed")
        self.snapshot.write_text("not committed")
        self.assertEqual(read_main(self.repo, None), data)
        self.assertIs(read_main(self.repo, data), data)
        self.git("restore", BASELINE)
        self.commit("Change just one reference")
        changed = read_main(self.repo, data)
        self.assertEqual(changed.results, [Result("alpha", 200, None, None, "micro", False), data.results[1]])

    def test_fetch_follows_main_without_changing_checkout_or_fetch_head(self):
        self.commit("Local work", (100, 200))
        with tempfile.TemporaryDirectory() as directory:
            remote = Path(directory)
            self.git("clone", "--quiet", "--bare", ".", str(remote))
            self.git("remote", "add", "origin", str(remote))
            self.git("-C", str(remote), "update-ref", "refs/heads/main", "HEAD")
            self.git("update-ref", MAIN, "HEAD^")
            cached = read_main(self.repo, None)
            fetch_head = self.repo / ".git/FETCH_HEAD"
            fetch_head.write_text("unrelated fetch")
            self.snapshot.write_text("local edits")
            with start_fetch(self.repo) as fetch:
                self.assertEqual(fetch.wait(timeout=5), 0)
            self.assertEqual(read_main(self.repo, cached).results[0].dark, 100)
            self.assertEqual(fetch_head.read_text(), "unrelated fetch")
            self.assertEqual(self.snapshot.read_text(), "local edits")

    def test_one_win_per_landing_with_biggest_relative_gain(self):
        self.git("checkout", "-qb", "topic")
        self.commit("Intermediate win (#777)", (120, 180))
        self.commit("Final counts", (100, 180))
        self.git("checkout", "-q", "HEAD~2")
        self.git("merge", "-q", "--no-ff", "topic", "-m", "Merge pull request #12 from owner/branch")
        self.commit("Direct push", (80, 150))
        self.commit("Smaller inputs (#13)", (40, 75), reset=True)
        self.commit("Regression (#14)", (50, 80))
        self.commit("Same product (#15)", (40, 100))
        self.commit("Squashed win (#16)", (40, 50))
        wins = recent_wins(self.repo, "HEAD")
        self.assertEqual([win.pr for win in wins], ["#16", "#12"])
        self.assertEqual(wins[0].merged.timestamp(), int(self.git("log", "-1", "--format=%ct")))
        self.assertAlmostEqual(wins[0].overall, 100 * (1 - 0.5**0.5))
        self.assertEqual((wins[1].name, wins[1].gain), ("alpha", 50))

    def test_only_latest_twenty_improving_prs(self):
        for number in range(1, 23):
            self.commit(f"Optimization (#{number})", (200 - number, 300))
        self.commit("Unrelated regression (#23)", (210, 300))
        wins = recent_wins(self.repo, "HEAD")
        self.assertEqual([win.pr for win in wins], [f"#{n}" for n in range(22, 2, -1)])

    def test_filter_keeps_wins_and_shows_means_for_each_category(self):
        data = Dashboard("a" * 40, [
            Result("a", 100, 50, 200, "apps", True),
            Result("b", 100, 200, 50, "apps", True),
            Result("c", 100, 100, None, "micro", False),
        ], [Win(datetime.now(timezone.utc), "#1", 1, "c", 2)])
        selected = data.select("apps")
        self.assertEqual(selected.results, data.results[:2])
        self.assertEqual(selected.wins, data.wins)
        labels, rust, roc = categories(data, 124, "apps", True)
        self.assertIn("[1 Applications 2]", labels)
        self.assertIn("2 Application components 0", labels)
        self.assertEqual(rust.split()[1:], ["1.000×", "1.000×", "—", "—", "—"])
        self.assertEqual(roc.split()[1:], ["—", "1.000×", "—", "—", "—"])
        strip = categories(data, 80, "micro", False)
        self.assertEqual(len(strip), 1)
        self.assertIn("[4 Micro 1]", strip[0])
        self.assertLessEqual(len(strip[0]), 80)

    def test_compact_pages_and_full_output(self):
        data = Dashboard("a" * 40, [Result("string_equality", 10401234, 20000000, None, "micro", True),
                                     Result("beta", 100, 200, 25, "apps", True)],
                         [Win(datetime(2027, 1, 1, 11, 12, tzinfo=timezone.utc),
                              "#1234", 0.001, "string_equality", 11.1)])
        compact = table(data, 80, 1, 0)
        self.assertTrue(all(len(line) <= 80 for line in compact))
        self.assertIn("0.520×", compact[-1])
        self.assertIn("—", compact[-1])
        self.assertIn("<0.01%", compact[-1])
        self.assertIn("#1234", table(data, 80, 1, 1)[-1])
        full = "\n".join(table(data, 124, 10, 0))
        for value in ("10,401,234", "2027-01-01 11:12", "beta", "0.500×", "4.000×"):
            self.assertIn(value, full)


if __name__ == "__main__":
    unittest.main()
