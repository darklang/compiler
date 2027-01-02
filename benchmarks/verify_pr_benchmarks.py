#!/usr/bin/env python3
"""Compare two compiler revisions under one benchmark contract and report workload changes."""

import argparse
import filecmp
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from compare_with_parent import git, parent_membership, resolve_parent
from benchmark_baseline import (
    TRACKS,
    BaselineError,
    CompilerAttribution,
    Snapshot,
    SuiteComparison,
    atomic_write_json,
    blocking_regressions,
    compare_dark_performance,
    comparison_dict,
    create_snapshot,
    load_dark_counts,
    machine_architecture,
)
from benchmark_profiles import load_profile, problem_dir
import robustness


BENCHMARKS = Path(__file__).resolve().parent
PROJECT = BENCHMARKS.parent
INFRASTRUCTURE = BENCHMARKS / "infrastructure"


def materialize_parent_sources(
    repo: Path,
    parent: str,
    problems: Path,
    names: list[str],
    exported: Path | None = None,
    additions: tuple[str, ...] = (),
) -> None:
    # The parent can predate the suite directories. Read its own tree even
    # when CI exports the files separately, then check every exported blob.
    tree = git(repo, "ls-tree", "-r", "--name-only", f"{parent}:benchmarks/problems")
    sources = {}
    for entry in tree.splitlines():
        path = Path(entry)
        if path.parts[-2:] == ("dark", "main.dark") and len(path.parts) in (3, 4):
            name = path.parts[-3]
            if name in sources:
                raise BaselineError(f"Duplicate parent benchmark: {name}")
            sources[name] = path
    for name in names:
        if name not in sources:
            if name not in additions:
                raise BaselineError(f"Missing parent benchmark: {name}")
            # A newly introduced workload has no previous source. Compile the
            # same parity-checked file with both compilers on its first PR.
            source = problem_dir(repo / "benchmarks", name) / "dark/main.dark"
            target = problems / source.relative_to(repo / "benchmarks/problems")
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
            continue
        source = sources[name]
        reference = f"{parent}:benchmarks/problems/{source.as_posix()}"
        if exported is None:
            contents = subprocess.check_output(["git", "-C", repo, "show", reference])
        else:
            contents = (exported / source).read_bytes()
            expected = git(repo, "rev-parse", "--verify", reference)
            actual = subprocess.check_output(
                ["git", "-C", repo, "hash-object", "--stdin"], input=contents,
            ).decode().strip()
            if actual != expected:
                raise BaselineError(f"Exported source does not match {reference}")
        target = problems / source if len(source.parts) == 4 else problems / "parent" / source
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(contents)


def build_and_smoke(
    compiler: Path, revision: str, output: Path, names: list[str], problems: Path, probes: Path
) -> None:
    version = subprocess.check_output([compiler, "--version"], text=True)
    build = next((line.removeprefix("Build: ") for line in version.splitlines()
                  if line.startswith("Build: ")), "")
    if not build or git(PROJECT, "rev-parse", "--verify", f"{build}^{{commit}}") != revision:
        raise BaselineError(f"{compiler}: expected a compiler built at {revision}, got {build!r}")
    subprocess.run([INFRASTRUCTURE / "build_dark_batch.sh", f"--compiler={compiler}",
                    f"--output-dir={output}", f"--problems-dir={problems}",
                    f"--extra-sources={probes}", *names], check=True)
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
        raise BaselineError(f"{output.name} {name} measurement failed. Full log: {log}") from error


def render_report(
    comparison: SuiteComparison,
    baseline: Snapshot,
    head: str,
    shared_count: int,
) -> str:
    changed = sorted(
        (row for row in comparison.rows if row.absolute_delta != 0),
        key=lambda row: (-row.percentage_delta, row.name),
    )
    blocking = {row.name for row in blocking_regressions(comparison)}
    workload_count = len(comparison.rows)
    verdict = "FAIL" if comparison.decision == "regressed" else "PASS"
    lines = [
        f"**{verdict}** · `{baseline.track.id}` · {comparison.decision}",
        "",
        f"Candidate `{head}` compared with parent `{baseline.compiler.commit}`.",
        "",
        f"Geometric mean current/parent instruction ratio **{comparison.ratio:.6f}** "
        f"({(comparison.ratio - 1) * 100:+.6f}%). "
        f"{len(changed)}/{workload_count} workloads changed. "
        f"{shared_count}/{workload_count} shared a measurement for byte-identical executables.",
        "",
    ]
    lines.extend(["| Suite | Workloads | Candidate / parent | Decision |", "| --- | ---: | ---: | --- |"])
    for suite, result in comparison.suites.items():
        lines.append(f"| {suite} | {len(result.rows)} | {result.ratio:.6f} | {result.decision} |")
    lines.append("")
    if not changed:
        lines.append("All workload instruction counts matched.")
    else:
        lines.extend([
            "| Workload | Parent instructions | Candidate instructions | Change | Status |",
            "| --- | ---: | ---: | ---: | --- |",
        ])
        for row in changed:
            if row.name in blocking:
                status = "**Blocking regression**"
            elif row.absolute_delta > 0:
                status = "**Slowdown**"
            else:
                status = "Improvement"
            lines.append(
                f"| `{row.name}` | {row.baseline:,} | {row.current:,} | "
                f"{row.absolute_delta:+,} ({row.percentage_delta:+.6f}%) | {status} |"
            )
    return "\n".join(lines) + "\n"


def verify(
    parent: str, parent_compiler: Path, output: Path, exported: Path | None = None,
) -> int:
    head = git(PROJECT, "rev-parse", "HEAD")
    names = load_profile(BENCHMARKS, "full")
    subprocess.run([sys.executable, INFRASTRUCTURE / "benchmark_parity.py", "check-profile", "full"], check=True)
    base = output / "base"
    candidate = output / "head"
    base.mkdir(parents=True)
    candidate.mkdir()
    original = parent_membership(PROJECT, parent, machine_architecture())
    if names[:len(original)] != original:
        raise BaselineError("candidate must retain the complete ordered parent profile")
    additions = tuple(names[len(original):])
    parent_problems = base / "problems"
    materialize_parent_sources(PROJECT, parent, parent_problems, names, exported, additions)
    probes = output / "robustness-sources"
    cases = robustness.generate(probes)
    build_and_smoke(parent_compiler, parent, base / "binaries", names, parent_problems, probes)
    build_and_smoke(
        PROJECT / "_build/default/bin/dark.exe", head, candidate / "binaries", names,
        BENCHMARKS / "problems", probes,
    )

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
    comparison = compare_dark_performance(BENCHMARKS, load_dark_counts(candidate, names), parent_counts)
    decision = comparison_dict(comparison, "full", snapshot, "live-parent")
    decision["candidate_commit"] = head
    decision["shared_executables"] = shared
    decision["profile_additions"] = list(additions)
    atomic_write_json(output / "decision.json", decision)
    report = render_report(comparison, snapshot, head, len(shared))
    if additions:
        report += "\nNew workloads compared on both compilers: " + ", ".join(additions) + ".\n"
    (output / "report.md").write_text(report, encoding="utf-8")
    print(report, end="")
    result = robustness.measure(output, cases, candidate / "binaries", base / "binaries")
    result.update(parent_commit=parent, candidate_commit=head)
    passed = robustness.publish(output, result)
    return 1 if comparison.decision == "regressed" or not passed else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--parent", required=True)
    parser.add_argument("--parent-compiler", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--parent-sources", type=Path, help="Exported parent benchmarks/problems directory")
    args = parser.parse_args()
    try:
        parent = resolve_parent(PROJECT, args.parent)
        return verify(parent, args.parent_compiler.resolve(), args.output.resolve(), args.parent_sources)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Benchmark verification failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
