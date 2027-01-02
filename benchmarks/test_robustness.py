#!/usr/bin/env python3
"""Check the optimization probe contract, measurement sharing and CI decisions."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import robustness as suite
from benchmark_profiles import BenchmarkInvocation
from robustness_cases import GROUPS, Group


class RobustnessTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def test_each_group_has_distinct_programs_with_one_contract(self):
        cases = suite.generate(self.root / "sources")
        self.assertEqual(len(cases), len({case.name for case in cases}))
        for group in GROUPS:
            members = [case for case in cases if case.name.startswith(group + ".")]
            self.assertEqual(members[0].name, group + ".direct")
            self.assertGreaterEqual(len(members), 3)
            self.assertEqual(len({(case.args, case.expected_stdout) for case in members}), 1)
            texts = {(self.root / "sources" / f"{case.name}.dark").read_text() for case in members}
            self.assertEqual(len(texts), len(members))

    def test_stale_and_noop_edits_fail(self):
        for old, new in [("missing text", "x"), ("let", "x"), ("let run", "let run")]:
            with self.subTest(old=old), self.assertRaises(ValueError):
                Group((), 0, {"bad": [(old, new)]}).sources("bitmap")

    def test_wrong_output_fails_even_with_a_valid_count(self):
        case = BenchmarkInvocation("bitmap.direct", ("2049",), "1024\n")
        result = subprocess.CompletedProcess([], 0, stdout="1025\n", stderr="==1== I   refs:  100")
        with patch.object(subprocess, "run", return_value=result), self.assertRaisesRegex(
                ValueError, "bitmap.direct.*output mismatch"):
            suite.measure_invocation(self.root / "binary", case, 30, "Dark")

    def test_per_variant_gate(self):
        self.assertFalse(suite.compare(100, 105, 100, 105))
        self.assertTrue(suite.compare(100, 106, 100, 106))
        self.assertFalse(suite.compare(1900, 1900, 100, 100))  # existing gap
        self.assertFalse(suite.compare(100, 100, 100, 50))  # only direct improved
        self.assertTrue(suite.compare(104, 106, 100, 100))  # lost parity

    def test_batch_appends_probes_in_the_same_compiler_process(self):
        sources = self.root / "sources"
        cases = suite.generate(sources, ["bitmap"])
        compiler = self.root / "compiler"
        compiler.write_text(f"""#!/usr/bin/env python3
from pathlib import Path
import sys
args = sys.argv[sys.argv.index('--') + 1:]
assert args[0].endswith('/fib/dark/main.dark')
assert len(args) == {2 * (len(cases) + 1)}
for output in args[1::2]:
    Path(output).touch()
""")
        compiler.chmod(0o755)
        subprocess.run([suite.ROOT / "infrastructure/build_dark_batch.sh", f"--compiler={compiler}",
                        f"--output-dir={self.root}", f"--extra-sources={sources}", "fib"], check=True)
        for case in cases:
            self.assertTrue((self.root / "robustness" / case.name).is_file())

    def test_only_identical_executables_and_contracts_share_measurements(self):
        cases = [BenchmarkInvocation("a.direct", ("1",), "1\n"),
                 BenchmarkInvocation("a.alias", ("1",), "1\n"),
                 BenchmarkInvocation("b.direct", ("2",), "2\n")]
        for side in ("base", "head"):
            root = self.root / side
            (root / "robustness").mkdir(parents=True)
            with (root / "batch.jsonl").open("w") as log:
                for case in cases:
                    path = root / "robustness" / case.name
                    path.write_text("changed" if side == "head" and case.name == "a.alias" else "same")
                    print(json.dumps(dict(output=str(path), milliseconds=50, status="compiled")), file=log)
        def count(path, case, timeout, language):
            return {"instructions": 120 if path.read_text() == "changed" else 100}
        with patch.object(suite, "measure_invocation", side_effect=count) as measure:
            result = suite.measure(self.root, cases, self.root / "head", self.root / "base")
        self.assertEqual(measure.call_count, 3)
        self.assertFalse(result["passed"])
        self.assertEqual([row["blocking"] for row in result["rows"]], [False, True, False])
        self.assertEqual(result["compilation_seconds"], {"parent": 0.15, "candidate": 0.15})

    def test_coverage_requires_a_real_group_or_reason(self):
        for trailer, allowed in [("", False), ("Robustness: typo", False),
                                 ("Robustness: bitmap", True), ("Robustness-Exempt:", False),
                                 ("Robustness-Exempt: Rename only", True)]:
            with self.subTest(trailer=trailer), patch.object(
                    suite, "git", side_effect=["src/passes/anf/SSAListPartition.ml", trailer]):
                if allowed:
                    suite.check_coverage("base")
                else:
                    with self.assertRaises(ValueError):
                        suite.check_coverage("base")
        for paths in ["docs/index.md", "src/backend/arm64/Peephole.ml\ntest/fixtures/robustness/bitmap.dark"]:
            with patch.object(suite, "git", side_effect=[paths]):
                suite.check_coverage("base")


if __name__ == "__main__":
    unittest.main()
