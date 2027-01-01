#!/usr/bin/env python3
"""Enforce source parity and profile-invocation contracts."""

import hashlib
import json
import sys
from pathlib import Path

from benchmark_profiles import informational_rust, load_invocation, load_profile, problem_dir, problem_dirs


ALLOWED_STATUSES = {"comparable", "incomparable", "reduced", "dark-only"}
ALLOWED_QUICK_STATUSES = {"comparable", "incomparable"}
DARK_EQUIVALENT_SOURCE_HASHES = (
    "dark_int64_argv_sha256",
    "dark_parenthesized_calls_sha256",
    "dark_explicit_integer_widths_sha256",
    "dark_constructor_patterns_sha256",
    "dark_integer_dict_keys_sha256",
    "dark_shared_collection_names_sha256",
    "dark_shared_numeric_text_names_sha256",
    "dark_shared_negate_trait_sha256",
    "dark_rebased_stdlib_traits_sha256",
    "dark_public_list_set_at_sha256",
    "dark_list_swaps_and_folds_sha256",
    "dark_workload_alignment_sha256",
)


def source_hash(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_tree_hash(path: Path) -> str:
    """Hash a Cargo benchmark's complete audited source tree deterministically."""
    digest = hashlib.sha256()
    files = sorted(
        candidate
        for candidate in path.rglob("*")
        if candidate.is_file()
        and not {"target", "build", ".koka", ".git"}.intersection(candidate.relative_to(path).parts)
        and candidate.name not in {"main", "quick", "benchmark"}
        and candidate.suffix not in {".o", ".hi", ".dyn_o", ".dyn_hi"}
    )
    for candidate in files:
        relative = candidate.relative_to(path).as_posix().encode()
        digest.update(relative)
        digest.update(b"\0")
        digest.update(candidate.read_bytes())
        digest.update(b"\0")
    return digest.hexdigest()


def load_contract(benchmarks_dir: Path) -> dict[str, dict[str, object]]:
    contract_path = benchmarks_dir / "PARITY.json"
    data = json.loads(contract_path.read_text())
    if data.get("schema") != 3 or not isinstance(data.get("benchmarks"), dict):
        raise ValueError("PARITY.json must use schema 3 and contain a benchmarks object")
    return data["benchmarks"]


def rust_comparison_status(benchmarks_dir: Path, benchmark: str, status: str) -> str:
    """Apply the scoring policy to the recorded workload status."""
    if status == "comparable" and benchmark in informational_rust(benchmarks_dir):
        return "incomparable"
    return status


def validate_entry(
    benchmarks_dir: Path, benchmark: str, entry: dict[str, object]
) -> list[str]:
    failures: list[str] = []
    status = entry.get("status")
    if status not in ALLOWED_STATUSES:
        return [f"{benchmark}: invalid parity status {status!r}"]

    directory = problem_dir(benchmarks_dir, benchmark)
    dark_source = directory / "dark" / "main.dark"
    rust_source = directory / "rust" / "main.rs"

    if not dark_source.is_file():
        failures.append(f"{benchmark}: missing Dark source")
    if status != "dark-only" and not rust_source.is_file():
        failures.append(f"{benchmark}: missing Rust source")
    if status != "comparable" and not entry.get("reason"):
        failures.append(f"{benchmark}: {status} status requires a reason")

    sources = (("dark", dark_source), ("rust", rust_source))
    for language, path in sources:
        if not path.is_file():
            continue
        expected_hash = entry.get(f"{language}_sha256")
        actual_hash = source_hash(path)
        # Reviewed source migrations keep the audited workload and invocation.
        migrated_hashes = (
            tuple(entry.get(key) for key in DARK_EQUIVALENT_SOURCE_HASHES)
            if language == "dark" else ()
        )
        if actual_hash != expected_hash and actual_hash not in migrated_hashes:
            failures.append(
                f"{benchmark}: {language} source changed since its parity audit "
                f"(expected {expected_hash or 'no hash'}, got {actual_hash})"
            )

    expected_tree_hash = entry.get("rust_tree_sha256")
    if expected_tree_hash is not None:
        actual_tree_hash = source_tree_hash(directory / "rust")
        if expected_tree_hash != actual_tree_hash:
            failures.append(
                f"{benchmark}: Rust source tree changed since its parity audit "
                f"(expected {expected_tree_hash}, got {actual_tree_hash})"
            )

    for mode in ("full", "quick"):
        try:
            load_invocation(benchmarks_dir, mode, benchmark)
        except ValueError as error:
            failures.append(str(error))

    quick = entry.get("quick")
    if not isinstance(quick, dict):
        failures.append(f"{benchmark}: missing quick parity contract")
        return failures

    quick_status = quick.get("status")
    if quick_status not in ALLOWED_QUICK_STATUSES:
        failures.append(f"{benchmark}: invalid quick parity status {quick_status!r}")
    if quick_status != "comparable" and not quick.get("reason"):
        failures.append(f"{benchmark}: incomparable quick status requires a reason")

    if set(quick) - {"status", "reason"}:
        failures.append(f"{benchmark}: quick parity must not duplicate source or output hashes")

    legacy = (
        directory / "dark" / "quick.dark",
        directory / "rust" / "quick.rs",
        directory / "quick_expected_output.txt",
        directory / "expected_output.txt",
        directory / "dark" / "expected_output.txt",
    )
    for path in legacy:
        if path.exists():
            failures.append(f"{benchmark}: legacy duplicated contract file remains: {path.name}")

    return failures


def main() -> int:
    valid_invocation = (
        (len(sys.argv) == 2 and sys.argv[1] == "check")
        or (len(sys.argv) == 3 and sys.argv[1] in {"check-profile", "status"})
        or (len(sys.argv) == 4 and sys.argv[1] == "status" and sys.argv[3] == "quick")
    )
    if not valid_invocation:
        print(
            "Usage: python3 benchmark_parity.py "
            "check | check-profile <profile> | status <benchmark> [quick]"
        )
        return 1

    benchmarks_dir = Path(__file__).resolve().parent.parent
    try:
        contract = load_contract(benchmarks_dir)
        problem_names = set(problem_dirs(benchmarks_dir))
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"Benchmark parity check failed: {error}")
        return 1

    if sys.argv[1] == "status":
        benchmark = sys.argv[2]
        entry = contract.get(benchmark)
        if entry is None:
            print(f"Error: no parity contract for {benchmark}")
            return 1
        selected_entry = entry.get("quick") if len(sys.argv) == 4 else entry
        if not isinstance(selected_entry, dict):
            print(f"Error: no quick parity contract for {benchmark}")
            return 1
        status = selected_entry.get("status", "invalid")
        print(rust_comparison_status(benchmarks_dir, benchmark, status))
        return 0

    failures = [
        f"{benchmark}: missing parity contract"
        for benchmark in sorted(problem_names - set(contract))
    ]
    failures.extend(
        f"{benchmark}: parity contract has no benchmark directory"
        for benchmark in sorted(set(contract) - problem_names)
    )

    selected = sorted(problem_names)
    if sys.argv[1] == "check-profile":
        try:
            selected = load_profile(benchmarks_dir, sys.argv[2])
        except ValueError as error:
            failures.append(str(error))
            selected = []
        if sys.argv[2] not in {"quick", "quick-fast"}:
            informational = informational_rust(benchmarks_dir)
            for benchmark in selected:
                status = contract.get(benchmark, {}).get("status")
                if benchmark in informational and status in {"incomparable", "reduced"}:
                    continue
                if status != "comparable":
                    failures.append(
                        f"{benchmark}: profile requires comparable status, got {status or 'missing'}"
                    )

    for benchmark in selected:
        entry = contract.get(benchmark)
        if entry is not None:
            failures.extend(validate_entry(benchmarks_dir, benchmark, entry))

    if failures:
        print("Benchmark parity check failed:")
        for failure in failures:
            print(f"  {failure}")
        return 1

    print(f"Verified parity contracts for {len(selected)} benchmark(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
