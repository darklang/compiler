#!/usr/bin/env python3
"""Measure the PR and its exact merge base under one benchmark contract."""

import argparse
import filecmp
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from compare_with_parent import git, resolve_parent
from benchmark_baseline import (
    BaselineError,
    CompilerAttribution,
    TRACKS,
    atomic_write_json,
    compare_dark_performance,
    comparison_dict,
    create_snapshot,
    load_dark_counts,
    machine_architecture,
    print_comparison,
)
from benchmark_profiles import load_profile


BENCHMARKS = Path(__file__).resolve().parent
PROJECT = BENCHMARKS.parent
INFRASTRUCTURE = BENCHMARKS / "infrastructure"


def build_and_smoke(compiler: Path, revision: str, output: Path, names: list[str]) -> None:
    version = subprocess.check_output([compiler, "--version"], text=True)
    build = next((line.removeprefix("Build: ") for line in version.splitlines()
                  if line.startswith("Build: ")), "")
    if not build or git(PROJECT, "rev-parse", "--verify", f"{build}^{{commit}}") != revision:
        raise BaselineError(f"{compiler}: expected a compiler built at {revision}, got {build!r}")
    subprocess.run([INFRASTRUCTURE / "build_dark_batch.sh", f"--compiler={compiler}",
                    f"--output-dir={output}", *names], check=True)
    subprocess.run([BENCHMARKS / "quick_check.sh", "--smoke", "--quiet",
                    f"--benchmarks={','.join(names)}", f"--prebuilt-dir={output}"], check=True)


def measure(name: str, binary: Path, executable: Path, output: Path) -> None:
    # Keep argv[0] and the working directory identical for the two executions.
    shutil.copy2(binary, executable)
    log = output / f"{name}.log"
    try:
        with log.open("w") as stream:
            subprocess.run([INFRASTRUCTURE / "cachegrind_runner.sh", name, output,
                            "comparable", "false", executable, "full"],
                           cwd=PROJECT, stdout=stream, stderr=subprocess.STDOUT, check=True)
    except subprocess.CalledProcessError as error:
        raise BaselineError(f"{name} measurement failed. Full log: {log}") from error


def verify(parent: str, parent_compiler: Path, output: Path) -> int:
    head = git(PROJECT, "rev-parse", "HEAD")
    names = load_profile(BENCHMARKS, "full")
    subprocess.run([sys.executable, INFRASTRUCTURE / "benchmark_parity.py", "check-profile", "full"], check=True)
    base = output / "base"
    candidate = output / "head"
    base.mkdir(parents=True)
    candidate.mkdir()
    build_and_smoke(parent_compiler, parent, base / "binaries", names)
    build_and_smoke(PROJECT / "_build/default/bin/dark.exe", head, candidate / "binaries", names)

    shared = []
    executable = output / "main"
    for name in names:
        base_binary = base / "binaries" / name / "dark/main"
        head_binary = candidate / "binaries" / name / "dark/main"
        print(f"Measuring {name}", flush=True)
        measure(name, head_binary, executable, candidate)
        if filecmp.cmp(base_binary, head_binary, shallow=False):
            # The same bytes receive the same arguments under the same harness.
            result = f"{name}_cachegrind.json"
            shutil.copyfile(candidate / result, base / result)
            shared.append(name)
        else:
            measure(name, base_binary, executable, base)

    parent_counts = load_dark_counts(base, names)
    track = TRACKS[f"{machine_architecture()}-full-cachegrind"]
    compiler = CompilerAttribution(parent, git(PROJECT, "log", "-1", "--format=%s", parent))
    snapshot = create_snapshot(BENCHMARKS, "dark", track, parent_counts,
                               datetime.now(timezone.utc).isoformat(), compiler)
    comparison = compare_dark_performance(load_dark_counts(candidate, names), parent_counts)
    decision = comparison_dict(comparison, "full", snapshot, "live-parent")
    decision["shared_executables"] = shared
    atomic_write_json(output / "decision.json", decision)
    print(f"PR base: {parent}. Shared measurement for {len(shared)}/{len(names)} byte-identical executables.")
    print_comparison(comparison, snapshot, summary_name="candidate/parent", details=False)
    return 1 if comparison.decision == "regressed" else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--parent", required=True)
    parser.add_argument("--parent-compiler", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        parent = resolve_parent(PROJECT, args.parent)
        return verify(parent, args.parent_compiler.resolve(), args.output.resolve())
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"PR benchmark verification failed: {error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
