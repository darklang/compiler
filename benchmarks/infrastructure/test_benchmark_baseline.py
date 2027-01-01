#!/usr/bin/env python3
"""Fast unit tests for canonical benchmark track identity and comparison."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from argparse import Namespace
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path

from benchmark_baseline import (
    BaselineError,
    BenchmarkCount,
    CompilerAttribution,
    TRACKS,
    compare_dark_performance,
    compare_implementations,
    comparison_dict,
    create_snapshot,
    load_snapshot,
    print_comparison,
    snapshot_path,
    write_snapshot,
    _quick_command,
)
from benchmark_profiles import load_invocation, load_profile
from reference_snapshots import source_path


class SuiteSelectionTests(unittest.TestCase):
    def test_runner_selects_each_workload_once_in_profile_order(self) -> None:
        root = Path(__file__).resolve().parents[1]
        for profile in ("full", "quick"):
            names = load_profile(root, profile)
            self.assertNotIn("static_site", names)
            directories = {path.name for path in (root / "problems").glob("*/*") if path.is_dir()}
            names.extend(sorted(directories.difference(names)))
            selected = []
            for suite in ("apps", "components", "games", "micro"):
                result = subprocess.check_output(
                    [root / "run_benchmarks.sh", "--list", "--suite", suite, profile], text=True
                ).splitlines()
                self.assertEqual(result, [n for n in names if (root / "problems" / suite / n).is_dir()])
                selected.extend(result)
            self.assertCountEqual(selected, names)

    def test_record_apps_requires_validated_application_counts(self) -> None:
        runner = Path(__file__).resolve().parents[1] / "run_benchmarks.sh"
        for options in (["--suite", "games"], ["--suite", "apps", "--skip-smoke"],
                        ["--suite", "apps", "--hyperfine"]):
            result = subprocess.run([runner, "--list", "--record-apps", *options], capture_output=True)
            self.assertNotEqual(result.returncode, 0)

    def test_single_suite_cannot_replace_or_verify_the_complete_snapshot(self) -> None:
        runner = Path(__file__).resolve().parents[1] / "run_benchmarks.sh"
        for option in ("--reset-dark-baseline", "--verify-parent", "--refresh-baseline=rust"):
            result = subprocess.run([runner, "--list", "--suite", "apps", option], capture_output=True)
            self.assertNotEqual(result.returncode, 0)

    def test_regression_profiles_include_the_new_programs_once(self) -> None:
        root = Path(__file__).resolve().parents[1]
        additions = {"astar", "base64_decode", "base64_encode", "constant_fold", "deriv",
                     "dissimilar", "jql", "json_decode", "lru", "pulldown_cmark", "words_trie",
                     "search_engine", "csv_analytics", "css_minify",
                     "source_stats", "python_lint", "js_minify", "svg_render"}
        for profile in ("full", "quick"):
            names = load_profile(root, profile, "arm64")
            self.assertTrue(additions.issubset(names))
            self.assertEqual(len(names), len(set(names)))

    def test_python_outputs_match_both_input_sizes(self) -> None:
        root = Path(__file__).resolve().parents[1]
        for profile in ("quick", "full"):
            for name in load_profile(root, profile):
                with self.subTest(profile=profile, name=name):
                    invocation = load_invocation(root, profile, name)
                    result = subprocess.check_output(
                        [sys.executable, source_path(root, name, "python"), *invocation.args],
                        text=True, timeout=30,
                    )
                    self.assertEqual(result, invocation.expected_stdout)

    def test_all_includes_diagnostic_workloads_within_their_suite(self) -> None:
        root = Path(__file__).resolve().parents[1]
        for suite in ("apps", "components", "games", "micro"):
            result = subprocess.check_output(
                [root / "run_benchmarks.sh", "--list", "--suite", suite, "all"], text=True
            ).splitlines()
            self.assertEqual(result, sorted(p.name for p in (root / "problems" / suite).iterdir() if p.is_dir()))


class BenchmarkTrackTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.benchmarks = Path(self.temporary.name)
        (self.benchmarks / "profiles.json").write_text(
            json.dumps(
                {
                    "schema": 1,
                    "profiles": {"quick": ["alpha", "beta"]},
                    "workloads": {
                        name: {
                            "quick": {
                                "args": ["10"],
                                "expected_stdout": f"{name}\n",
                            }
                        }
                        for name in ("alpha", "beta")
                    },
                }
            )
        )
        for name in ("alpha", "beta"):
            (self.benchmarks / "problems" / "micro" / name).mkdir(parents=True)
        (self.benchmarks / "PARITY.json").write_text(
            json.dumps(
                {
                    "schema": 3,
                    "benchmarks": {
                        name: {
                            "quick": {
                                "status": "comparable",
                                "dark_source_sha256": name,
                                "rust_source_sha256": name,
                            }
                        }
                        for name in ("alpha", "beta")
                    },
                }
            )
        )
        self.compiler = CompilerAttribution("a" * 40, "candidate")

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def snapshot(self, language: str, track_id: str, values: tuple[int, int]):
        return create_snapshot(
            self.benchmarks,
            language,
            TRACKS[track_id],
            (BenchmarkCount("alpha", values[0]), BenchmarkCount("beta", values[1])),
            "2026-08-30T00:00:00+00:00",
            self.compiler,
        )

    def test_parent_projection_requires_unchanged_original_contracts(self) -> None:
        track = TRACKS["arm64-full-cachegrind"]
        path = snapshot_path(self.benchmarks, "dark", track)
        manifest = self.benchmarks / "profiles.json"
        profiles = json.loads(manifest.read_text())
        profiles["profiles"]["full"] = ["alpha", "beta"]
        for workload in profiles["workloads"].values():
            workload["full"] = workload["quick"]
        manifest.write_text(json.dumps(profiles))
        parity = self.benchmarks / "PARITY.json"
        contract = json.loads(parity.read_text())
        for entry in contract["benchmarks"].values():
            entry["status"] = "comparable"
        parity.write_text(json.dumps(contract))
        write_snapshot(path, self.snapshot("dark", track.id, (100, 200)))
        (self.benchmarks / "problems/micro/gamma").mkdir()
        profiles["workloads"]["gamma"] = profiles["workloads"]["alpha"]
        profiles["profiles"]["full"].append("gamma")
        manifest.write_text(json.dumps(profiles))
        contract["benchmarks"]["gamma"] = {"status": "reduced"}
        parity.write_text(json.dumps(contract))
        original = ["alpha", "beta"]
        with self.assertRaises(BaselineError):
            load_snapshot(path, self.benchmarks, "dark", track)
        snapshot = load_snapshot(path, self.benchmarks, "dark", track, parent_profile=original)
        self.assertEqual([row.name for row in snapshot.benchmarks], original)
        with self.assertRaisesRegex(BaselineError, "ordered parent"):
            load_snapshot(path, self.benchmarks, "dark", track, parent_profile=["beta", "alpha"])
        profiles["workloads"]["beta"]["full"]["args"] = ["42"]
        manifest.write_text(json.dumps(profiles))
        with self.assertRaisesRegex(BaselineError, "digest"):
            load_snapshot(path, self.benchmarks, "dark", track, parent_profile=original)

    def test_snapshot_paths_include_complete_track_identity(self) -> None:
        cachegrind = snapshot_path(
            self.benchmarks, "dark", TRACKS["arm64-quick-cachegrind"]
        )
        qemu = snapshot_path(
            self.benchmarks, "dark", TRACKS["x86_64-quick-qemu"]
        )
        self.assertNotEqual(cachegrind, qemu)
        self.assertEqual(qemu.name, "dark-x86_64-quick-qemu.json")

    def test_canonical_complete_profile_is_named_full(self) -> None:
        full = TRACKS["arm64-full-cachegrind"]

        self.assertEqual(full.profile, "full")
        self.assertNotIn("arm64-routine-cachegrind", TRACKS)

    def test_profile_invocation_owns_arguments_and_expected_stdout(self) -> None:
        invocation = load_invocation(self.benchmarks, "quick-fast", "alpha")
        self.assertEqual(invocation.args, ("10",))
        self.assertEqual(invocation.expected_stdout, "alpha\n")

    def test_target_inputs_are_used_for_execution_and_snapshot_validation(self) -> None:
        manifest = self.benchmarks / "profiles.json"
        data = json.loads(manifest.read_text())
        data["architecture_workloads"] = {
            "x86_64": {"alpha": {"quick": {"args": ["20"], "expected_stdout": "large\n"}}}
        }
        manifest.write_text(json.dumps(data))
        target = load_invocation(self.benchmarks, "quick-fast", "alpha", "amd64")
        self.assertEqual((target.args, target.expected_stdout), (("20",), "large\n"))
        self.assertEqual(load_invocation(self.benchmarks, "quick", "alpha", "arm64").args, ("10",))
        self.assertEqual(load_invocation(self.benchmarks, "quick", "beta", "x86_64").args, ("10",))

        track = TRACKS["x86_64-quick-qemu"]
        path = snapshot_path(self.benchmarks, "dark", track)
        write_snapshot(path, self.snapshot("dark", track.id, (100, 200)))
        data["workloads"]["alpha"]["quick"]["args"] = ["5"]
        manifest.write_text(json.dumps(data))
        load_snapshot(path, self.benchmarks, "dark", track)
        data["architecture_workloads"]["x86_64"]["alpha"]["quick"]["args"] = ["21"]
        manifest.write_text(json.dumps(data))
        with self.assertRaisesRegex(BaselineError, "contract"):
            load_snapshot(path, self.benchmarks, "dark", track)

    def test_loading_rejects_a_different_measurement_track(self) -> None:
        source_track = TRACKS["x86_64-quick-qemu"]
        path = snapshot_path(self.benchmarks, "dark", source_track)
        write_snapshot(path, self.snapshot("dark", source_track.id, (100, 200)))
        with self.assertRaisesRegex(BaselineError, "track"):
            load_snapshot(
                path,
                self.benchmarks,
                "dark",
                TRACKS["x86_64-quick-cachegrind"],
            )

    def test_dark_rust_multiplier_requires_matching_track_and_names(self) -> None:
        track = TRACKS["x86_64-quick-qemu"]
        dark = self.snapshot("dark", track.id, (200, 800))
        rust = self.snapshot("rust", track.id, (100, 200))
        comparison = compare_implementations(dark, rust)
        self.assertAlmostEqual(comparison.ratio, 2.8284271247461903)

    def test_duplicate_workload_names_across_suites_are_invalid(self) -> None:
        (self.benchmarks / "problems/apps/alpha").mkdir(parents=True)
        with self.assertRaisesRegex(ValueError, "duplicate benchmark"):
            load_profile(self.benchmarks, "quick")

    def test_small_suite_loss_blocks_a_larger_gain_elsewhere(self) -> None:
        problems = self.benchmarks / "problems"
        (problems / "apps").mkdir()
        (problems / "micro/alpha").rename(problems / "apps/alpha")
        comparison = compare_dark_performance(
            self.benchmarks,
            (BenchmarkCount("alpha", 10001), BenchmarkCount("beta", 5000)),
            (BenchmarkCount("alpha", 10000), BenchmarkCount("beta", 10000)),
        )
        self.assertLess(comparison.ratio, 1)
        self.assertEqual(comparison.decision, "regressed")
        self.assertEqual(comparison.suites["apps"].decision, "regressed")
        self.assertEqual(comparison.suites["micro"].decision, "improved")

    def test_individual_regression_overrides_aggregate_improvement(self) -> None:
        comparison = compare_dark_performance(
            self.benchmarks,
            (BenchmarkCount("alpha", 1002), BenchmarkCount("beta", 800)),
            (BenchmarkCount("alpha", 1000), BenchmarkCount("beta", 1000)),
        )
        self.assertEqual(comparison.decision, "regressed")
        self.assertLess(comparison.ratio, 1)

    def test_individual_regression_threshold_is_strict(self) -> None:
        baseline = (
            BenchmarkCount("alpha", 1_000_000),
            BenchmarkCount("beta", 1_000_000),
        )
        below = compare_dark_performance(
            self.benchmarks,
            (BenchmarkCount("alpha", 1_000_999), BenchmarkCount("beta", 900_000)),
            baseline,
        )
        at = compare_dark_performance(
            self.benchmarks,
            (BenchmarkCount("alpha", 1_001_000), BenchmarkCount("beta", 900_000)),
            baseline,
        )
        self.assertEqual(below.decision, "improved")
        self.assertEqual(at.decision, "regressed")

    def test_concise_comparison_omits_baseline_and_per_benchmark_rows(self) -> None:
        baseline = self.snapshot("dark", "arm64-quick-cachegrind", (100, 200))
        comparison = compare_implementations(
            baseline,
            self.snapshot("rust", "arm64-quick-cachegrind", (100, 200)),
        )

        output = StringIO()
        with redirect_stdout(output):
            print_comparison(comparison, baseline, details=False)

        self.assertEqual(
            output.getvalue(),
            "Dark suite: equal; current/baseline geometric ratio 1.000000\n",
        )

    def test_fast_projection_does_not_mutate_canonical_track_identity(self) -> None:
        baseline = self.snapshot("dark", "arm64-quick-cachegrind", (100, 200))
        decision = comparison_dict(
            compare_implementations(
                baseline,
                self.snapshot("rust", "arm64-quick-cachegrind", (100, 200)),
            ),
            "quick-fast",
            baseline,
            "projection-only",
        )
        self.assertEqual(decision["track"]["profile"], "quick")
        self.assertEqual(decision["selection_profile"], "quick-fast")

    def test_targeted_quick_comparison_projects_without_advancing_snapshot(self) -> None:
        track = TRACKS["arm64-quick-cachegrind"]
        baseline = self.snapshot("dark", track.id, (100, 200))
        baseline_path = snapshot_path(self.benchmarks, "dark", track)
        write_snapshot(baseline_path, baseline)
        counts_path = self.benchmarks / "counts.tsv"
        counts_path.write_text("alpha\t80\n")
        decision_path = self.benchmarks / "decision.json"

        output = StringIO()
        with redirect_stdout(output):
            result = _quick_command(
                Namespace(
                    benchmarks_dir=str(self.benchmarks),
                    track=track.id,
                    counts=str(counts_path),
                    commit="b" * 40,
                    subject="targeted candidate",
                    timestamp="2026-08-30T01:00:00+00:00",
                    decision_json=str(decision_path),
                    fast=False,
                    reset=False,
                    quiet=True,
                    selection="alpha",
                )
            )

        self.assertEqual(result, 0)
        self.assertIn("Dark targeted selection: improved", output.getvalue())
        self.assertIn(
            "Dark quick snapshot: preserved (targeted-only)", output.getvalue()
        )
        self.assertEqual(
            load_snapshot(baseline_path, self.benchmarks, "dark", track).benchmarks,
            baseline.benchmarks,
        )
        decision = json.loads(decision_path.read_text())
        self.assertEqual(decision["decision"], "improved")
        self.assertEqual(decision["snapshot_action"], "targeted-only")
        self.assertEqual(decision["selection_profile"], "targeted")
        self.assertEqual(decision["selected_benchmarks"], ["alpha"])
        self.assertFalse(decision["promotion_eligible"])
        self.assertEqual(decision["candidate"]["commit"], "b" * 40)
        self.assertAlmostEqual(decision["current_baseline_ratio"], 0.8)
        self.assertEqual(decision["benchmarks"][0]["baseline"], 100)
        self.assertEqual(decision["benchmarks"][0]["current"], 80)

    def test_targeted_quick_comparison_rejects_snapshot_reset(self) -> None:
        track = TRACKS["arm64-quick-cachegrind"]
        write_snapshot(
            snapshot_path(self.benchmarks, "dark", track),
            self.snapshot("dark", track.id, (100, 200)),
        )
        counts_path = self.benchmarks / "counts.tsv"
        counts_path.write_text("alpha\t80\n")

        with self.assertRaisesRegex(BaselineError, "targeted.*cannot reset"):
            _quick_command(
                Namespace(
                    benchmarks_dir=str(self.benchmarks),
                    track=track.id,
                    counts=str(counts_path),
                    commit="b" * 40,
                    subject="targeted candidate",
                    timestamp="2026-08-30T01:00:00+00:00",
                    decision_json=str(self.benchmarks / "decision.json"),
                    fast=False,
                    reset=True,
                    quiet=True,
                    selection="alpha",
                )
            )


if __name__ == "__main__":
    unittest.main()
