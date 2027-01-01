#!/usr/bin/env python3
"""Fast tests for task-parent benchmark comparison behavior."""

from __future__ import annotations

import json
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from compare_with_parent import compare_with_parent, resolve_parent
from benchmark_baseline import BaselineError


class ResolveParentTests(unittest.TestCase):
    def test_default_parent_is_the_upstream_merge_base(self) -> None:
        with patch(
            "compare_with_parent.git",
            side_effect=("a" * 40, "a" * 40, ""),
        ) as git:
            parent = resolve_parent(Path("/repo"), None)

        self.assertEqual(parent, "a" * 40)
        self.assertEqual(
            [call.args[1:] for call in git.call_args_list],
            [
                ("merge-base", "HEAD", "@{upstream}"),
                ("rev-parse", "--verify", f"{'a' * 40}^{{commit}}"),
                ("merge-base", "--is-ancestor", "a" * 40, "HEAD"),
            ],
        )

    def test_explicit_parent_must_be_an_ancestor(self) -> None:
        with patch(
            "compare_with_parent.git",
            side_effect=("b" * 40, BaselineError("not an ancestor")),
        ):
            with self.assertRaisesRegex(BaselineError, "not an ancestor"):
                resolve_parent(Path("/repo"), "task-base")


class CompareWithParentTests(unittest.TestCase):
    def setUp(self) -> None:
        self.project_root = Path(__file__).resolve().parent.parent
        self.snapshot_path = (
            self.project_root
            / "benchmarks/baselines/dark-arm64-full-cachegrind.json"
        )
        self.snapshot = json.loads(self.snapshot_path.read_text())
        self.temporary = tempfile.TemporaryDirectory()
        self.results = Path(self.temporary.name)
        for row in self.snapshot["benchmarks"]:
            result = {
                "results": [
                    {
                        "language": "Dark",
                        "instructions": row["instructions"],
                    }
                ]
            }
            (self.results / f"{row['name']}_cachegrind.json").write_text(
                json.dumps(result)
            )

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def compare(self) -> tuple[int, str]:
        output = StringIO()
        with (
            patch(
                "compare_with_parent.git", side_effect=[
                    (self.project_root / "benchmarks/profiles.json").read_text(),
                    self.snapshot_path.read_text(),
                ]
            ),
            patch("compare_with_parent.machine_architecture", return_value="arm64"),
            redirect_stdout(output),
        ):
            result = compare_with_parent(
                self.project_root, self.results, "a" * 40, quiet=True
            )
        return result, output.getvalue()

    def test_equal_measurements_report_parent_ratio_without_rerunning(self) -> None:
        result, output = self.compare()

        self.assertEqual(result, 0)
        self.assertIn("Dark candidate/parent: equal; current/parent geometric ratio 1.000000", output)
        for suite in ("apps", "components", "games", "micro"):
            self.assertIn(f"{suite}: equal", output)

    def test_parent_regression_fails(self) -> None:
        first = self.snapshot["benchmarks"][0]
        path = self.results / f"{first['name']}_cachegrind.json"
        document = json.loads(path.read_text())
        document["results"][0]["instructions"] += 1
        path.write_text(json.dumps(document))

        result, output = self.compare()

        self.assertEqual(result, 1)
        self.assertIn("Dark candidate/parent: regressed", output)

    def test_parent_rejects_individual_loss_hidden_by_aggregate_gain(self) -> None:
        first, second = self.snapshot["benchmarks"][:2]
        for row, count in (
            (first, (first["instructions"] * 1001 + 999) // 1000),
            (second, second["instructions"] // 2),
        ):
            path = self.results / f"{row['name']}_cachegrind.json"
            document = json.loads(path.read_text())
            document["results"][0]["instructions"] = count
            path.write_text(json.dumps(document))

        result, output = self.compare()

        self.assertEqual(result, 1)
        self.assertIn("Dark candidate/parent: regressed", output)
        self.assertIn(first["name"], output)

    def test_quiet_output_names_a_slowdown_even_when_gate_passes(self) -> None:
        slower, faster = (self.snapshot["benchmarks"][index] for index in (0, 2))
        for row, count in (
            (slower, slower["instructions"] + 1),
            (faster, faster["instructions"] // 2),
        ):
            path = self.results / f"{row['name']}_cachegrind.json"
            document = json.loads(path.read_text())
            document["results"][0]["instructions"] = count
            path.write_text(json.dumps(document))

        result, output = self.compare()

        self.assertEqual(result, 0)
        self.assertIn(f"slowdown: {slower['name']}", output)
        self.assertNotIn(faster["name"], output)


if __name__ == "__main__":
    unittest.main()
