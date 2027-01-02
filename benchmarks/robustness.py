#!/usr/bin/env python3
"""Measure equivalent Dark programs independently of the canonical scores."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time

from compare_with_parent import git
from benchmark_baseline import atomic_write_json, machine_architecture
from benchmark_profiles import BenchmarkInvocation
from cachegrind_measure import measure_invocation


ROOT = Path(__file__).resolve().parent
FIXTURES = Path("test/fixtures/robustness")
sys.path.insert(0, str(ROOT.parent / FIXTURES))
from robustness_cases import GROUPS

BUDGET_SECONDS = 30
REGRESSION_PERCENT = 5


def generate(directory: Path, groups=GROUPS) -> list[BenchmarkInvocation]:
    """Materialize one set of sources for both compilers, including new cases."""
    directory.mkdir(parents=True)
    cases = []
    for group in groups:
        workload = GROUPS[group]
        for variant, source in workload.sources(group).items():
            name = f"{group}.{variant}"
            (directory / f"{name}.dark").write_text(source)
            cases.append(BenchmarkInvocation(name, workload.args, f"{workload.answer}\n"))
    return cases


def compile_seconds(directory: Path, cases: list[BenchmarkInvocation]) -> float:
    # Batch timers cover individual source compilations after the shared setup.
    expected = {directory / "robustness" / case.name for case in cases}
    total = 0.0
    for line in (directory / "batch.jsonl").read_text().splitlines():
        item = json.loads(line)
        path = Path(item["output"])
        if path in expected and item["status"] == "compiled":
            expected.remove(path)
            total += item["milliseconds"]
    if expected:
        raise ValueError(f"Missing successful compilation for {sorted(expected)}")
    return total / 1000


def compare(parent: int, current: int, parent_direct: int, direct: int) -> bool:
    """Block material slowdowns and loss of previously close performance."""
    limit = 100 + REGRESSION_PERCENT
    if current * 100 > parent * limit:
        return True
    # A faster direct form alone must never invalidate another implementation.
    return (current > parent and parent * 100 <= parent_direct * limit
            and current * 100 > max(direct, parent_direct) * limit)


def measure(output: Path, cases: list[BenchmarkInvocation], candidate: Path,
            base: Path | None = None) -> dict:
    start = time.monotonic()
    directories = {"candidate": candidate}
    if base is not None:
        directories["parent"] = base
    compilation = {rev: compile_seconds(directory, cases) for rev, directory in directories.items()}
    rows = []
    counts = {}
    references = {}
    executable = output / "robustness-main"
    for case in cases:
        group, variant = case.name.split(".", 1)
        row = {"group": group, "variant": variant}
        for rev, directory in directories.items():
            binary = directory / "robustness" / case.name
            # Reuse a run only for the same executable, input AND expected output.
            key = (hashlib.sha256(binary.read_bytes()).digest(), case.args, case.expected_stdout)
            if key not in counts:
                shutil.copy2(binary, executable)
                counts[key] = measure_invocation(executable, case, 30, f"Dark {rev}")["instructions"]
            row[rev] = counts[key]
        if variant == "direct":
            references[group] = row
        ref = references[group]
        row["relative_to_direct"] = row["candidate"] / ref["candidate"]
        row["blocking"] = False
        if base is not None:
            row["parent_relative_to_direct"] = row["parent"] / ref["parent"]
            row["candidate_over_parent"] = row["candidate"] / row["parent"]
            row["blocking"] = compare(row["parent"], row["candidate"], ref["parent"], ref["candidate"])
        rows.append(row)
    measurement = time.monotonic() - start
    return {
        "architecture": machine_architecture(), "rows": rows, "executions": len(counts),
        "passed": not any(row["blocking"] for row in rows),
        "compilation_seconds": compilation, "measurement_seconds": measurement,
        "incremental_seconds": sum(compilation.values()) + measurement,
    }


def publish(output: Path, result: dict) -> bool:
    total = result["incremental_seconds"]
    verdict = "PASS" if result["passed"] else "FAIL"
    lines = [
        f"**{verdict}** · optimization robustness · {result['architecture']}",
        "",
        f"{len(result['rows'])} variants · {result['executions']} Cachegrind executions · "
        f"{total:.2f}s estimated incremental cost (target {BUDGET_SECONDS}s).",
        "Includes batch compilation of probes and measurement. Excludes shared setup.",
        "",
        "Direct ratios compare each variant with its group's direct form on the same compiler.",
        "Existing gaps are diagnostic. Blocking regressions are marked individually.",
        "",
        "| Group | Variant | Parent | Candidate | Change | Parent / direct | Candidate / direct | Status |",
        "| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |",
    ]
    for row in result["rows"]:
        parent = change = ratio = "—"
        if "parent" in row:
            parent = f"{row['parent']:,}"
            change = f"{row['candidate_over_parent'] - 1:+.2%}"
            ratio = f"{row['parent_relative_to_direct']:.3f}×"
        status = "**Regression**" if row["blocking"] else ""
        if not status and row["relative_to_direct"] > 1 + REGRESSION_PERCENT / 100:
            status = "Gap"
        lines.append(f"| {row['group']} | {row['variant']} | {parent} | {row['candidate']:,} | "
                     f"{change} | {ratio} | {row['relative_to_direct']:.3f}× | {status} |")
    if total > BUDGET_SECONDS:
        lines.extend(["", "**Over budget.** Review probe sizes and the number of cases."])
    report = "\n".join(lines) + "\n"
    atomic_write_json(output / "robustness.json", result)
    (output / "robustness.md").write_text(report)
    print(report, end="")
    return result["passed"]


def check_coverage(base: str) -> None:
    paths = git(ROOT.parent, "diff", "--no-renames", "--name-only", base, "HEAD").splitlines()
    if not any(path.startswith(("src/passes/", "src/backend/", "src/driver/SSAPipeline.",
                                "src/driver/NativePipeline.", "src/driver/SourcePreparation."))
               and path.endswith((".ml", ".mli")) for path in paths):
        return
    sources = {FIXTURES / f"{group}.dark" for group in GROUPS}
    sources.add(FIXTURES / "robustness_cases.py")
    if any(Path(path) in sources for path in paths):
        return
    trailers = git(ROOT.parent, "log", "--format=%(trailers:unfold)", f"{base}..HEAD")
    for line in trailers.splitlines():
        field, _, value = line.partition(":")
        if field == "Robustness" and value.strip() in GROUPS:
            print(f"Existing optimization coverage: {value.strip()}")
            return
        if field == "Robustness-Exempt" and value.strip():
            print(f"Optimization coverage exemption for review: {value.strip()}")
            return
    raise ValueError("Compiler change needs a robustness case or a commit trailer "
                     "'Robustness: <group>' or 'Robustness-Exempt: <reason>'. "
                     "See benchmarks/targeted/README.md.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-coverage", metavar="BASE")
    parser.add_argument("--compiler", type=Path, default=ROOT.parent / "_build/default/bin/dark.exe")
    parser.add_argument("--parent-compiler", type=Path)
    parser.add_argument("--group", nargs="+", choices=GROUPS)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.check_coverage:
        check_coverage(args.check_coverage)
        return 0
    if not args.output:
        parser.error("--output is required for measurement")
    output = args.output.resolve()
    sources = output / "sources"
    cases = generate(sources, args.group or GROUPS)
    candidate = output / "head"
    base = output / "base" if args.parent_compiler else None
    for compiler, directory in [(args.compiler, candidate), (args.parent_compiler, base)]:
        if compiler:
            subprocess.run([ROOT / "infrastructure/build_dark_batch.sh", f"--compiler={compiler}",
                            f"--output-dir={directory}", f"--extra-sources={sources}"], check=True)
    return 0 if publish(output, measure(output, cases, candidate, base)) else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"Robustness check failed: {error}")
