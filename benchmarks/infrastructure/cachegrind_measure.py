#!/usr/bin/env python3
"""Measure a native benchmark once and validate stdout from that same execution."""

from pathlib import Path
import signal
import subprocess
import sys

from benchmark_profiles import BenchmarkInvocation, load_invocation
from diagnostic_references import parse_instruction_count


def measure_binary(root: Path, binary: Path, name: str, profile: str,
                   timeout: int | None, language: str) -> dict:
    invocation = load_invocation(root, profile, name)
    return measure_invocation(binary, invocation, timeout, language)


def measure_invocation(binary: Path, invocation: BenchmarkInvocation,
                       timeout: int | None, language: str) -> dict:
    name = invocation.name
    measured = subprocess.run([
        "valgrind", "--tool=cachegrind", "--cache-sim=no", "--branch-sim=no",
        "--main-stacksize=536870912", "--cachegrind-out-file=/dev/null", str(binary), *invocation.args,
    ], check=True, capture_output=True, text=True, timeout=timeout)
    if measured.stdout != invocation.expected_stdout:
        raise ValueError(f"{name} {language} output mismatch: expected "
                         f"{invocation.expected_stdout!r}, got {measured.stdout!r}")
    return {"name": name, "instructions": parse_instruction_count(measured.stderr), "output_valid": True}


if __name__ == "__main__":
    # Bash background workers inherit an ignored SIGINT. Dark would then
    # skip installing its terminal handler and count fewer startup instructions.
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, signal.SIG_DFL)
    root = Path(__file__).resolve().parents[1]
    name, profile, language, binary = sys.argv[1:]
    try:
        print(measure_binary(root, Path(binary), name, profile, None, language)["instructions"])
    except subprocess.CalledProcessError as error:
        sys.exit(f"{name} {language} exited {error.returncode}: {error.stderr}")
    except (OSError, ValueError) as error:
        sys.exit(str(error))
