"""Known answers for the application ports and their shared, multiline inputs."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from application_inputs import application_input
from benchmark_baseline import contract_digest
from benchmark_profiles import load_invocation
from reference_snapshots import workload_digest

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "problems/apps"


class ApplicationInputTests(unittest.TestCase):
    def run_reference(self, name, *args):
        return subprocess.check_output(
            [sys.executable, APPS / name / "python/main.py", *args], text=True
        )

    def test_search_accumulates_scores_and_breaks_ties_by_document_id(self):
        source = "Red\tred blue\nBlue\tred red\nBlue\tred red"
        queries = "BLUE red;red -blue;red|blue;missing"
        # Each term occurs in all three documents. Each match has weight
        # (3 title + 2 body) * (10000 // 4) across the two terms.
        hits = "3[0:12500,1:12500,2:12500]"
        self.assertEqual(self.run_reference("search_engine", source, queries),
                         f"{hits};0[];{hits};0[]\n")

    def test_csv_quotes_exact_deadline_late_pending_and_unmatched(self):
        source = (
            '"Noise, Park",DEP,7\n"Sign ""down""",DOT,8\n\n'
            '1,West,"Noise, Park",7\n2,East,"Sign ""down""",9\n'
            '3,East,"Sign ""down""",\n4,East,Other,5'
        )
        self.assertEqual(self.run_reference("csv_analytics", source),
                         "East/DOT,1,0,1,9;West/DEP,0,1,0,7\n")

    def test_css_merges_only_adjacent_equivalent_rules_after_compaction(self):
        css = (
            "a { margin: 0px 1px 0px 1px; color: #AABBCC; } /* hi */ "
            "b > c {margin:0 1px;color:#abc} d{padding:1px 2px 3px 4px;color:#ABCDEF}"
            "e{margin:0 1px;color:#abc}"
        )
        output = ("a,b>c{margin:0 1px;color:#abc}d{padding:1px 2px 3px 4px;color:#abcdef}"
                  "e{margin:0 1px;color:#abc}")
        checksum = 0
        for byte in output.encode():
            checksum = (checksum * 131 + byte) % 1000000007
        self.assertEqual(self.run_reference("css_minify", css), f"3 {checksum}\n")

    def test_shell_receives_multiline_arguments_intact(self):
        for name in ("search_engine", "csv_analytics", "css_minify"):
            with self.subTest(name=name):
                args = load_invocation(ROOT, "full", name).args
                self.assertIn("\n", args[0])
                raw = subprocess.check_output(
                    [sys.executable, ROOT / "infrastructure/benchmark_profiles.py",
                     "arguments0", "full", name]
                )
                self.assertEqual(raw, b"".join(arg.encode() + b"\0" for arg in args))

    def test_snapshot_identity_covers_the_selected_document_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "problems/apps/search_engine"
            app.mkdir(parents=True)
            contract = {"args": [{"input_rows": 1}, "red"], "expected_stdout": "0[]\n"}
            (root / "profiles.json").write_text(json.dumps({
                "schema": 1, "profiles": {"full": ["search_engine"]},
                "workloads": {"search_engine": {"full": contract}},
            }))
            (root / "PARITY.json").write_text(json.dumps({
                "schema": 3, "benchmarks": {"search_engine": {"status": "incomparable"}},
            }))

            def digests(documents):
                (app / "input.txt").write_text(documents)
                return (contract_digest(root, "full"),
                        workload_digest(root, "full", "search_engine"))

            original = digests("Blue\tgreen")
            self.assertEqual(original, digests("Blue\tgreen\nNext\tpage"))
            changed = digests("Blue\tyellow")
            self.assertNotEqual(original[0], changed[0])
            self.assertNotEqual(original[1], changed[1])

    def test_rejects_bad_sizes_and_unavailable_documents(self):
        for size in (False, 0, -1, "1", 999999):
            with self.subTest(size=size), self.assertRaises(ValueError):
                application_input(APPS / "search_engine", size)
