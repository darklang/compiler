#!/usr/bin/env python3
"""Check that the CI benchmark report exposes individual losses and the gate result."""

import subprocess
import tempfile
import unittest
from pathlib import Path

from verify_pr_benchmarks import materialize_parent_sources, render_report
from benchmark_baseline import (
    TRACKS,
    BaselineError,
    BenchmarkCount,
    CompilerAttribution,
    Snapshot,
    compare_dark_performance,
)


class BenchmarkReportTests(unittest.TestCase):
    def report(self, parent_counts: dict[str, int], head_counts: dict[str, int]) -> str:
        baseline = tuple(BenchmarkCount(name, count) for name, count in parent_counts.items())
        head = tuple(BenchmarkCount(name, count) for name, count in head_counts.items())
        snapshot = Snapshot(
            schema_version=1,
            suite="test",
            language="dark",
            track=TRACKS["arm64-full-cachegrind"],
            contract_sha256="",
            generated_at="",
            compiler=CompilerAttribution("a" * 40, "Parent"),
            benchmarks=baseline,
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in parent_counts:
                (root / "problems/games" / name).mkdir(parents=True)
            result = compare_dark_performance(root, head, baseline)
            return render_report(result, snapshot, "b" * 40, 0)

    def test_parent_build_uses_sources_from_the_parent_revision(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            repo = Path(directory)
            subprocess.run(["git", "init", "--quiet", repo], check=True)
            source = repo / "benchmarks/problems/example/dark/main.dark"
            source.parent.mkdir(parents=True)
            before = b"Stdlib.Cli.__Args.int64 0z\n"
            after = b"Stdlib.Cli.__Args.int64 0L\n"
            source.write_bytes(before)
            subprocess.run(["git", "-C", repo, "add", "benchmarks"], check=True)
            subprocess.run(
                ["git", "-C", repo, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                 "commit", "--quiet", "-m", "Parent"],
                check=True,
            )
            source.write_bytes(after)
            parent_problems = repo / "output" / "problems"
            materialize_parent_sources(repo, "HEAD", parent_problems, ["example"])
            self.assertEqual((parent_problems / "parent/example/dark/main.dark").read_bytes(), before)
            self.assertEqual(source.read_bytes(), after)
            verified = repo / "verified" / "problems"
            materialize_parent_sources(repo, "HEAD", verified, ["example"], parent_problems / "parent")
            self.assertEqual((verified / "parent/example/dark/main.dark").read_bytes(), before)
            (parent_problems / "parent/example/dark/main.dark").write_bytes(after)
            with self.assertRaisesRegex(BaselineError, "Exported source does not match"):
                materialize_parent_sources(repo, "HEAD", verified, ["example"], parent_problems / "parent")

    def test_parent_build_reads_categorized_sources(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            repo = Path(directory)
            subprocess.run(["git", "init", "--quiet", repo], check=True)
            source = repo / "benchmarks/problems/apps/example/dark/main.dark"
            source.parent.mkdir(parents=True)
            source.write_bytes(b"123")
            subprocess.run(["git", "-C", repo, "add", "benchmarks"], check=True)
            subprocess.run(["git", "-C", repo, "-c", "user.name=Test", "-c",
                            "user.email=test@example.com", "commit", "-qm", "Parent"], check=True)
            materialize_parent_sources(repo, "HEAD", repo / "output", ["example"], repo / "benchmarks/problems")
            self.assertEqual((repo / "output/apps/example/dark/main.dark").read_bytes(), b"123")

    def test_only_new_profile_entries_can_supply_a_missing_parent_source(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "--quiet", root], check=True)
            source = root / "benchmarks/problems/apps/example/dark/main.dark"
            source.parent.mkdir(parents=True)
            (root / "benchmarks/problems/README.md").write_text("Workloads")
            subprocess.run(["git", "-C", root, "add", "benchmarks"], check=True)
            subprocess.run(["git", "-C", root, "-c", "user.name=Test", "-c",
                            "user.email=test@example.com", "commit", "-qm", "Parent"], check=True)
            source.write_bytes(b"123")
            with self.assertRaisesRegex(BaselineError, "Missing parent benchmark"):
                materialize_parent_sources(root, "HEAD", root / "out", ["example"])
            materialize_parent_sources(root, "HEAD", root / "out", ["example"], additions=("example",))
            self.assertEqual((root / "out/apps/example/dark/main.dark").read_bytes(), b"123")

    def test_exact_threshold_blocks_even_with_suite_improvement(self) -> None:
        report = self.report(
            {"large_win": 2000, "blocking": 1000, "small_loss": 2000, "equal": 1000},
            {"large_win": 1000, "blocking": 1001, "small_loss": 2001, "equal": 1000},
        )
        self.assertIn("**FAIL**", report)
        self.assertIn("3/4 workloads changed", report)
        self.assertIn(
            "| `blocking` | 1,000 | 1,001 | +1 (+0.100000%) | **Blocking regression** |",
            report,
        )
        self.assertIn(
            "| `small_loss` | 2,000 | 2,001 | +1 (+0.050000%) | **Slowdown** |", report
        )
        self.assertLess(report.index("`blocking`"), report.index("`small_loss`"))
        self.assertLess(report.index("`small_loss`"), report.index("`large_win`"))
        self.assertNotIn("`equal`", report)

    def test_passing_report_still_marks_a_small_loss(self) -> None:
        report = self.report({"win": 2000, "loss": 2000}, {"win": 1000, "loss": 2001})
        self.assertIn("**PASS**", report)
        self.assertIn("**Slowdown**", report)

    def test_equal_counts_are_reported_without_workload_rows(self) -> None:
        report = self.report({"same": 1000}, {"same": 1000})
        self.assertIn("**PASS**", report)
        self.assertIn("**1.000000**", report)
        self.assertIn("All workload instruction counts matched.", report)
        self.assertNotIn("| Workload |", report)


if __name__ == "__main__":
    unittest.main()
