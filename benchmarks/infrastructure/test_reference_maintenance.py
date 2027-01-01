"""Reference preservation and compatibility tests; no real toolchains run."""

import json
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from benchmark_baseline import (
    BenchmarkCount, CompilerAttribution, TRACKS, contract_digest, create_snapshot, snapshot_names, write_snapshot,
)
from cachegrind_processor import load_reference_counts
from benchmark_reports import application_counts, generate_reports, report_for_track, server_table
from cachegrind_measure import measure_binary
from reference_cli import record_applications, refresh
from reference_snapshots import measured_reference, read_json, reference_path, row_status, save_reference, source_digest


def fixture(root: Path, names: tuple[str, ...] = ("alpha", "beta")) -> None:
    """Declare two workloads to exercise independent row compatibility."""
    workloads, parity = {}, {}
    for name in names:
        for language, extension, source in (
            ("dark", "dark", "1L"), ("rust", "rs", "fn main() {}"), ("python", "py", "print(1)"),
        ):
            path = root / "problems" / "micro" / name / language / f"main.{extension}"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(source)
        workloads[name] = {mode: {"args": ["1"], "expected_stdout": "1\n"} for mode in ("full", "quick")}
        parity[name] = {"status": "comparable", "quick": {"status": "comparable"},
                        "dark_sha256": source_digest(root, name, "dark"),
                        "rust_sha256": source_digest(root, name, "rust")}
    (root / "profiles.json").write_text(json.dumps({"schema": 1,
        "profiles": {"full": list(names), "quick": list(names)}, "workloads": workloads}))
    (root / "PARITY.json").write_text(json.dumps({"schema": 3, "benchmarks": parity}))
    dark = create_snapshot(root, "dark", TRACKS["arm64-full-cachegrind"],
        [BenchmarkCount(name, count) for name, count in zip(names, (200, 300, 6400))],
        "2026-09-30T00:00:00+00:00", CompilerAttribution("a" * 40, "fixture"))
    write_snapshot(root / "baselines" / "dark-arm64-full-cachegrind.json", dark)


def reference(root: Path, language: str, names: tuple[str, ...] = ("alpha", "beta")) -> dict:
    return measured_reference(root, language, "full", "arm64", "fixture-version", "2026-09-30T00:00:00+00:00",
        [{"name": name, "instructions": 100, "output_valid": True} for name in names], [], [], {})


class ReferenceMaintenanceTests(unittest.TestCase):
    def test_regular_snapshots_supply_the_roc_comparison(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            for name in ("alpha", "beta"):
                source = root / "problems/micro" / name / "roc/main.roc"
                source.parent.mkdir()
                source.write_text("fixture")
            save_reference(root, reference(root, "rust"))
            roc = reference(root, "roc")
            roc["benchmarks"][1]["instructions"] = 150
            save_reference(root, roc)
            generate_reports(root)
            def beta():
                return next(line for line in (root / "RESULTS.md").read_text().splitlines() if "beta" in line)
            self.assertIn("3.000×", beta())
            self.assertIn("2.000×", beta())
            with patch("benchmark_baseline.machine_architecture", return_value="arm64"):
                references = load_reference_counts(root, "full")
            self.assertEqual([row["language"] for row in references["beta"]], ["rust", "roc"])
            source.write_text("changed")
            generate_reports(root)
            self.assertIn("3.000×", beta())
            self.assertNotIn("2.000×", beta())

    def test_parity_review_preserves_existing_measurements(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            contract = read_json(root / "PARITY.json")
            beta = contract["benchmarks"]["beta"]
            beta.update(status="reduced", reason="subset")
            beta["quick"] = {"status": "incomparable", "reason": "subset"}
            (root / "PARITY.json").write_text(json.dumps(contract))
            dark = create_snapshot(root, "dark", TRACKS["arm64-full-cachegrind"],
                [BenchmarkCount("alpha", 200), BenchmarkCount("beta", 300)],
                "2026-09-30T00:00:00+00:00", CompilerAttribution("a" * 40, "fixture"))
            write_snapshot(root / "baselines/dark-arm64-full-cachegrind.json", dark)
            save_reference(root, reference(root, "rust"))
            quick_digest = contract_digest(root, "quick", "arm64")
            _, headline = report_for_track(root, "arm64-full-cachegrind")
            self.assertEqual(headline["micro"], (1, "unavailable"))

            beta.update(status="comparable", snapshot_status="reduced",
                        audit="Both implementations cover the profiled input.")
            del beta["reason"]
            beta["quick"] = {"status": "comparable", "snapshot_status": "incomparable"}
            (root / "PARITY.json").write_text(json.dumps(contract))

            self.assertEqual(contract_digest(root, "quick", "arm64"), quick_digest)
            self.assertEqual(snapshot_names(root, "rust", "full", "arm64"), ("alpha", "beta"))
            report, headline = report_for_track(root, "arm64-full-cachegrind")
            self.assertEqual(headline["micro"], (2, "2.449x"))
            self.assertIn("3.000x", report)

    def test_diagnostics_reject_mismatched_measured_stdout(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            result = SimpleNamespace(stdout="1", stderr="==1== I refs: 100\n")
            with patch("cachegrind_measure.subprocess.run", return_value=result) as run:
                with self.assertRaisesRegex(ValueError, "Dark output mismatch"):
                    measure_binary(root, root / "binary", "alpha", "full", 60, "Dark")
                run.assert_called_once()

    def test_application_pairs_require_complete_runs_and_current_sources(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            (root / "problems/micro").rename(root / "problems/apps")
            (root / "run_timestamp.txt").write_text("2026-09-30T00:00:00+00:00")
            (root / "compiler_version.txt").write_text("a" * 40)
            for name in ("alpha", "beta"):
                (root / f"{name}_cachegrind.json").write_text(json.dumps({
                    "results": [{"language": "dark", "instructions": 200}]}))
            track = "arm64-full-cachegrind"
            path = reference_path(root, track, "applications")
            with patch("reference_cli.machine_architecture", return_value="arm64"), \
                 patch("reference_cli.command_version", return_value="fixture"), \
                 patch("reference_cli.measure_rust", side_effect=reference(root, "rust")["benchmarks"]):
                record_applications(root, root, "full")
            before = path.read_bytes()
            self.assertIn("Geometric mean", (root / "RESULTS.md").read_text())
            (root / "beta_cachegrind.json").unlink()
            with self.assertRaisesRegex(ValueError, "missing beta"):
                record_applications(root, root, "full")
            self.assertEqual(before, path.read_bytes())

            contract = read_json(root / "PARITY.json")
            contract["benchmarks"]["beta"].update(status="incomparable", reason="pending review")
            (root / "PARITY.json").write_text(json.dumps(contract))
            generate_reports(root)
            report = (root / "RESULTS.md").read_text()
            self.assertIn("informational", report)
            self.assertIn("2.000x", report)
            self.assertNotIn("Geometric mean", report)
            contract["benchmarks"]["beta"]["status"] = "comparable"
            del contract["benchmarks"]["beta"]["reason"]
            (root / "PARITY.json").write_text(json.dumps(contract))
            (root / "problems/apps/beta/rust/main.rs").write_text("fn main() { return; }")
            self.assertEqual(application_counts(root, track)["rust"], {"alpha": 100})
            generate_reports(root)
            self.assertNotIn("Geometric mean", (root / "RESULTS.md").read_text())

    def test_server_report_requires_both_successful_measurements(self) -> None:
        result = {"workloads": {
            path: {"connections": 16, "pipeline": depth,
                   "dark": {"rps": 50, "requests": 500, "errors": 0, "p99_ms": 5},
                   "axum": {"rps": 100, "requests": 1000, "errors": 0, "p99_ms": 2}}
            for path, depth in (("/plaintext", 16), ("/json", 1))
        }}
        report = "\n".join(server_table(result))
        self.assertEqual(report.count("0.500x"), 2)
        result["workloads"]["/json"]["axum"]["errors"] = 1
        with self.assertRaisesRegex(ValueError, "invalid HTTP measurement"):
            server_table(result)
        del result["workloads"]["/json"]
        with self.assertRaisesRegex(ValueError, "invalid HTTP load configuration"):
            server_table(result)

    def test_refresh_rejects_omitted_or_output_invalid_implementations(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            rows = reference(root, "python")["benchmarks"]
            with self.assertRaisesRegex(ValueError, "every available implementation"):
                measured_reference(root, "python", "full", "arm64", "v1",
                                   "2026-09-30T00:00:00+00:00", rows[:1], [], [], {})
            rows[0]["output_valid"] = False
            with self.assertRaisesRegex(ValueError, "output-invalid"):
                measured_reference(root, "python", "full", "arm64", "v1",
                                   "2026-09-30T00:00:00+00:00", rows, [], [], {})

    def test_one_changed_workload_preserves_other_rows(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            document = reference(root, "python")
            profiles = read_json(root / "profiles.json")
            profiles["workloads"]["alpha"]["full"]["args"] = ["2"]
            (root / "profiles.json").write_text(json.dumps(profiles))
            self.assertEqual(row_status(root, document, document["benchmarks"][0], "full"), "stale workload")
            self.assertEqual(row_status(root, document, document["benchmarks"][1], "full"), "current")

    def test_source_change_invalidates_measurement(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            document = reference(root, "python")
            (root / "problems" / "micro" / "alpha" / "python" / "main.py").write_text("print(2)")
            self.assertEqual(row_status(root, document, document["benchmarks"][0], "full"), "stale source")

    def test_failed_refresh_preserves_selected_and_other_languages(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            for language in ("python", "rust"):
                save_reference(root, reference(root, language))
            paths = [reference_path(root, "arm64-full-cachegrind", language) for language in ("python", "rust")]
            before = [path.read_bytes() for path in paths]
            args = SimpleNamespace(language="python", profile="full", timeout=60)
            with patch("reference_cli.preflight", return_value=("fixture-version", {})), \
                 patch("reference_cli.measure_one", side_effect=ValueError("output mismatch")):
                with self.assertRaisesRegex(ValueError, "output mismatch"):
                    refresh(root, args)
            self.assertEqual([path.read_bytes() for path in paths], before)

    def test_successful_refresh_preserves_other_language(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            save_reference(root, reference(root, "rust"))
            path = reference_path(root, "arm64-full-cachegrind", "rust")
            before = path.read_bytes()
            args = SimpleNamespace(language="python", profile="full", timeout=60)
            with patch("reference_cli.preflight", return_value=("fixture-version", {})), \
                 patch("reference_cli.command_version", return_value="fixture-version"), \
                 patch("reference_cli.machine_architecture", return_value="arm64"), \
                 patch("reference_cli.measure_one", side_effect=lambda _root, _temp, name, *_args:
                       {"name": name, "instructions": 150, "output_valid": True}):
                refresh(root, args)
            self.assertEqual(path.read_bytes(), before)
            self.assertIn("unaudited", (root / "reports" / "arm64-full-cachegrind.md").read_text())

    def test_invalid_snapshot_preserves_previous_reference(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            document = reference(root, "python")
            save_reference(root, document)
            path = reference_path(root, "arm64-full-cachegrind", "python")
            before = path.read_bytes()
            document["benchmarks"][0]["instructions"] = -1
            with self.assertRaises(ValueError):
                save_reference(root, document)
            self.assertEqual(path.read_bytes(), before)

    def test_parallel_refresh_orders_rows_and_preserves_snapshot_on_failure(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            save_reference(root, reference(root, "python"))
            path = reference_path(root, "arm64-full-cachegrind", "python")
            args = SimpleNamespace(language="python", profile="full", timeout=60, jobs=2)
            beta_finished = threading.Event()

            def measure(_root, _temporary, name, *_args):
                if name == "alpha":
                    if not beta_finished.wait(5):
                        raise RuntimeError("second worker did not run")
                else:
                    beta_finished.set()
                return {"name": name, "instructions": 150, "output_valid": True}

            with patch("reference_cli.preflight", return_value=("fixture-version", {})), \
                 patch("reference_cli.command_version", return_value="fixture-version"), \
                 patch("reference_cli.machine_architecture", return_value="arm64"), \
                 patch("reference_cli.measure_one", side_effect=measure):
                refresh(root, args)
            self.assertEqual([row["name"] for row in read_json(path)["benchmarks"]], ["alpha", "beta"])
            before = path.read_bytes()
            with patch("reference_cli.preflight", return_value=("fixture-version", {})), \
                 patch("reference_cli.measure_one", side_effect=ValueError("output mismatch")):
                with self.assertRaisesRegex(ValueError, "output mismatch"):
                    refresh(root, args)
            self.assertEqual(path.read_bytes(), before)

    def test_report_check_is_read_only_and_deterministic(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            generate_reports(root)
            path = root / "RESULTS.md"
            path.write_text("outdated\n")
            self.assertIn(path, generate_reports(root, check=True))
            self.assertEqual(path.read_text(), "outdated\n")
            generate_reports(root)
            self.assertEqual(generate_reports(root, check=True), [])

    def test_aggregate_names_fixed_workloads_and_missing_languages(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture(root)
            save_reference(root, reference(root, "rust"))
            report, headline = report_for_track(root, "arm64-full-cachegrind")
            self.assertEqual(headline, {"micro": (2, "2.449x"), "all": (2, "2.449x")})
            self.assertIn("`alpha`, `beta`", report)
            self.assertIn("Darklang interpreter", report)
            self.assertIn("incomplete", report)
            self.assertIn("missing implementation", report)

    def test_partial_language_does_not_shrink_other_aggregates(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            names = ("fib", "tak", "fft")
            fixture(root, names)
            rust = measured_reference(root, "rust", "full", "arm64", "fixture", "2026-09-30T00:00:00+00:00",
                [{"name": name, "instructions": 100, "output_valid": True} for name in names], [], [], {})
            save_reference(root, rust)
            (root / "problems/components").mkdir()
            (root / "problems/micro/fft").rename(root / "problems/components/fft")
            (root / "problems/components/fft/python/main.py").unlink()
            save_reference(root, reference(root, "python", names[:2]))
            report, headline = report_for_track(root, "arm64-full-cachegrind")
            self.assertEqual(headline, {"components": (1, "64.000x"), "micro": (2, "2.449x"), "all": (3, "7.268x")})
            original = report.split("### Microbenchmarks")[1].split("### All 3 workloads")[0]
            full = report.split("### All 3 workloads")[1]
            self.assertRegex(original, r"Darklang\s*\|\s*2\.449x\s*\|\s*500\s*\|\s*2/2")
            self.assertRegex(full, r"Darklang\s*\|\s*7\.268x\s*\|\s*6,900\s*\|\s*3/3")
            self.assertRegex(full, r"Python\s*\|\s*unavailable\s*\|\s*unavailable\s*\|\s*2/3")


if __name__ == "__main__":
    unittest.main()
