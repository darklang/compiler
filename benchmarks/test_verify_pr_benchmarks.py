#!/usr/bin/env python3
"""Check that the CI benchmark report exposes individual losses and the gate result."""

import unittest

from verify_pr_benchmarks import render_report
from benchmark_baseline import (
    TRACKS,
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
        return render_report(compare_dark_performance(head, baseline), snapshot, "b" * 40, 0)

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
