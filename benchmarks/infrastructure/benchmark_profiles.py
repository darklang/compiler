#!/usr/bin/env python3
"""Load benchmark membership, argv workloads, and expected stdout."""

import json
import platform
import sys
from dataclasses import dataclass
from pathlib import Path

from application_inputs import application_input


SUITES = {
    "apps": "Applications",
    "components": "Application components",
    "games": "Benchmark games",
    "micro": "Microbenchmarks",
}


def problem_dirs(root: Path) -> dict[str, Path]:
    """The directory is the only declaration of a workload's suite."""
    paths = {}
    for suite in (root / "problems").iterdir():
        if not suite.is_dir():
            continue
        if suite.name not in SUITES:
            raise ValueError(f"unknown benchmark suite: {suite.name}")
        for path in suite.iterdir():
            if path.is_dir():
                if path.name in paths:
                    raise ValueError(f"duplicate benchmark: {paths[path.name]} and {path}")
                paths[path.name] = path
    return paths


def problem_dir(root: Path, name: str) -> Path:
    paths = problem_dirs(root)
    if name not in paths:
        raise ValueError(f"unknown benchmark: {name}")
    return paths[name]


def suite_groups(root: Path, names: list[str]) -> dict[str, list[str]]:
    paths = problem_dirs(root)
    groups = {suite: [] for suite in SUITES}
    for name in names:
        if name not in paths:
            raise ValueError(f"unknown benchmark: {name}")
        groups[paths[name].parent.name].append(name)
    return {suite: group for suite, group in groups.items() if group}


@dataclass(frozen=True)
class BenchmarkInvocation:
    name: str
    args: tuple[str, ...]
    expected_stdout: str


def _load_contract(benchmarks_dir: Path) -> dict[str, object]:
    path = benchmarks_dir / "profiles.json"
    data = json.loads(path.read_text())
    if data.get("schema") != 1:
        raise ValueError("profiles.json must use schema 1")
    if not isinstance(data.get("profiles"), dict) or not isinstance(data.get("workloads"), dict):
        raise ValueError("profiles.json must contain profiles and workloads objects")
    return data


def workload_profile_name(name: str) -> str:
    return "quick" if name in {"quick", "quick-fast"} else name


def architecture_key(architecture: str) -> str:
    arch = architecture.lower()
    return {"amd64": "x86_64", "aarch64": "arm64"}.get(arch, arch)


def load_invocation(
    benchmarks_dir: Path, profile: str, benchmark: str, architecture: str | None = None
) -> BenchmarkInvocation:
    data = _load_contract(benchmarks_dir)
    workloads = data["workloads"]
    mode = workload_profile_name(profile)
    workload = workloads.get(benchmark) if isinstance(workloads, dict) else None
    # A track can retain its previous inputs until it has a complete native reset.
    arch = architecture_key(architecture or platform.machine())
    overrides = data.get("architecture_workloads", {}).get(arch, {}).get(benchmark, {})
    if not isinstance(overrides, dict):
        raise ValueError(f"invalid {arch} workload for {benchmark}")
    invocation = overrides.get(mode, workload.get(mode)) if isinstance(workload, dict) else None
    if not isinstance(invocation, dict):
        raise ValueError(f"no {mode} workload declared for {benchmark}")
    args = invocation.get("args")
    expected = invocation.get("expected_stdout")
    if not isinstance(args, list) or not args:
        raise ValueError(f"{benchmark} {mode} requires arguments")
    resolved = []
    for arg in args:
        if isinstance(arg, dict) and arg.keys() == {"input_rows"}:
            arg = application_input(problem_dir(benchmarks_dir, benchmark), arg["input_rows"])
        if not isinstance(arg, str) or not arg or "\0" in arg:
            raise ValueError(f"{benchmark} {mode} args must be non-empty strings without NUL")
        resolved.append(arg)
    if not isinstance(expected, str) or not expected.endswith("\n"):
        raise ValueError(f"{benchmark} {mode} expected_stdout must end in a newline")
    return BenchmarkInvocation(benchmark, tuple(resolved), expected)


def profile_names(data: dict, name: str, architecture: str) -> list[str]:
    """Read ordered membership, including from a parent revision's manifest."""
    profiles = data["profiles"]
    benchmarks = profiles.get(name) if isinstance(profiles, dict) else None
    if not isinstance(benchmarks, list):
        raise ValueError(f"unknown benchmark profile: {name}")
    if not benchmarks or not all(isinstance(benchmark, str) and benchmark for benchmark in benchmarks):
        raise ValueError(f"benchmark profile is empty: {name}")
    if len(benchmarks) != len(set(benchmarks)):
        raise ValueError(f"benchmark profile contains duplicates: {name}")

    # Tracks expand only when their complete native snapshots are available.
    excluded = data.get("architecture_exclusions", {}).get(architecture_key(architecture), [])
    return [benchmark for benchmark in benchmarks if benchmark not in excluded]


def load_profile(benchmarks_dir: Path, name: str, architecture: str | None = None) -> list[str]:
    benchmarks = profile_names(_load_contract(benchmarks_dir), name, architecture or platform.machine())
    paths = problem_dirs(benchmarks_dir)
    missing = [benchmark for benchmark in benchmarks if benchmark not in paths]
    if missing:
        raise ValueError(
            f"benchmark profile {name} contains unknown benchmarks: {', '.join(missing)}"
        )
    for benchmark in benchmarks:
        load_invocation(benchmarks_dir, name, benchmark, architecture)
    return benchmarks


def runner_selection(root: Path, profile: str) -> list[str]:
    """The diagnostic 'all' selection includes workloads outside the scored profiles."""
    return sorted(problem_dirs(root)) if profile == "all" else load_profile(root, profile)


def main() -> int:
    benchmarks_dir = Path(__file__).resolve().parent.parent
    try:
        if len(sys.argv) == 2:
            profile = sys.argv[1]
            names = runner_selection(benchmarks_dir, profile)
            print("\n".join(names))
        elif len(sys.argv) == 3 and sys.argv[1] == "directory":
            print(problem_dir(benchmarks_dir, sys.argv[2]))
        elif len(sys.argv) == 4 and sys.argv[1] == "suite":
            profile, suite = sys.argv[2:]
            # Suite runs can include workloads outside the regression profiles.
            names = runner_selection(benchmarks_dir, profile)
            if profile in {"full", "quick"}:
                names.extend(sorted(set(problem_dirs(benchmarks_dir)) - set(names)))
            groups = suite_groups(benchmarks_dir, names)
            if suite not in groups:
                raise ValueError(f"unknown or empty suite for {profile}: {suite}")
            print("\n".join(groups[suite]))
        elif len(sys.argv) == 4:
            invocation = load_invocation(benchmarks_dir, sys.argv[2], sys.argv[3])
            if sys.argv[1] == "arguments":
                print("\n".join(invocation.args))
            elif sys.argv[1] == "arguments0":
                # Preserve newlines and tabs within each argv element for Bash mapfile.
                for arg in invocation.args:
                    sys.stdout.buffer.write(arg.encode("utf-8") + b"\0")
            elif sys.argv[1] == "expected":
                print(invocation.expected_stdout, end="")
            else:
                raise ValueError(f"unknown operation: {sys.argv[1]}")
        else:
            raise ValueError("expected PROFILE, directory NAME, or suite|arguments|arguments0|expected PROFILE NAME")
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
