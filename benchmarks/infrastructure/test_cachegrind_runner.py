#!/usr/bin/env python3
"""Focused tests for instruction-only Cachegrind measurement."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from benchmark_profiles import load_invocation


INFRASTRUCTURE_DIR = Path(__file__).resolve().parent
RUNNER = INFRASTRUCTURE_DIR / "cachegrind_runner.sh"


class CachegrindRunnerTests(unittest.TestCase):
    def test_validates_one_instruction_only_run_even_in_background(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            binary = root / "benchmark"
            invocation = load_invocation(Path(__file__).resolve().parents[1], "full", "ackermann")
            binary.write_text(
                "#!/bin/sh\n"
                'echo invoked >> "$0.calls"\n'
                # The runtime installs handlers only for signals that are not ignored.
                "python3 -c 'import signal; assert all(signal.getsignal(s) != signal.SIG_IGN "
                "for s in (signal.SIGINT, signal.SIGTERM))' || exit 1\n"
                f'echo {int(invocation.expected_stdout)}\n'
            )
            binary.chmod(0o755)

            tool_dir = root / "bin"
            tool_dir.mkdir()
            arguments_log = root / "valgrind-arguments"
            valgrind = tool_dir / "valgrind"
            valgrind.write_text(
                "#!/bin/sh\n"
                "printf '%s\\n' \"$@\" > \"$FAKE_VALGRIND_ARGUMENTS\"\n"
                "printf '==1== I refs: 123,456\\n' >&2\n"
                'while [ "${1#--}" != "$1" ]; do shift; done\n'
                'exec "$@"\n'
            )
            valgrind.chmod(0o755)

            environment = os.environ.copy()
            environment["PATH"] = f"{tool_dir}:{environment['PATH']}"
            environment["FAKE_VALGRIND_ARGUMENTS"] = str(arguments_log)
            completed = subprocess.run(
                [
                    "sh", "-c", 'trap "" INT TERM; exec "$@"', "background",
                    str(RUNNER),
                    "ackermann",
                    str(root),
                    "comparable",
                    "false",
                    str(binary),
                    "full",
                ],
                check=False,
                capture_output=True,
                text=True,
                env=environment,
            )

            self.assertEqual(
                completed.returncode, 0, completed.stdout + completed.stderr
            )
            self.assertEqual((root / "benchmark.calls").read_text(), "invoked\n")
            arguments = arguments_log.read_text().splitlines()
            self.assertEqual(arguments[-len(invocation.args):], list(invocation.args))
            self.assertIn("--cache-sim=no", arguments)
            self.assertIn("--branch-sim=no", arguments)
            self.assertNotIn("--cache-sim=yes", arguments)
            self.assertNotIn("--branch-sim=yes", arguments)
            result = json.loads((root / "ackermann_cachegrind.json").read_text())
            self.assertEqual(
                result,
                {
                    "benchmark": "ackermann",
                    "results": [{"language": "dark", "instructions": 123456}],
                },
            )
            # A count alone cannot validate a failed or incorrect measured run.
            for body in ("echo wrong", f"echo {int(invocation.expected_stdout)}; exit 1"):
                binary.write_text(f"#!/bin/sh\n{body}\n")
                failed = subprocess.run(completed.args, capture_output=True, env=environment)
                self.assertNotEqual(failed.returncode, 0)
                self.assertEqual(json.loads((root / "ackermann_cachegrind.json").read_text())["results"], [])


if __name__ == "__main__":
    unittest.main()
