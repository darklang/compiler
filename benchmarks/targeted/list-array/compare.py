"""Compare closed-list workloads using built compilers and pinned QEMU counts."""

import argparse
import hashlib
import json
from pathlib import Path
import platform
import re
import statistics
import subprocess
import tempfile
import time


CASES = {
    "main": "8205000\n", "shared": "360000\n", "captured-list": "9\n",
    "edge-cases": "0\n", "effect-order": "1\n2\n3\n4\n3\n2\n9\n",
    "large-unique": "-32000\n", "large-shared": "31968000\n",
    "runtime-unique": "769500\n", "runtime-shared": "6412500\n",
    "runtime-small": "45000\n", "cross-function": "8205000\n",
    "map-fold": "1613234176\n",
    "branch-unique": "960000\n", "branch-shared": "1414500\n",
    "update-bulk": "524799\n", "update-prepend": "524799\n", "update-shared": "1049599\n",
    "update-borrowed": "529850\n", "update-descendant": "1573652\n", "update-slice": "32767\n",
    "update-early-drop": "526848\n",
    "update-join": "524799\n", "update-swap": "524801\n", "update-mutual": "524799\n",
    "update-exclusive": "480250\n", "update-exclusive-skew": "1898\n",
    "update-exclusive-shared": "1005050\n",
    "update-scalar": "480250\n", "update-scalar-shared": "1005050\n",
    "update-multi": "1006024\n", "update-multi-tuple": "1006024\n",
    "update-multi-shared": "1530824\n",
    "update-scalar-strings": "2047\n",
    "update-fallback": "524799\n", "update-fallback-alias": "524799\n",
    "update-fallback-invalid": "524800\n", "update-fallback-rows": "2047\n",
    "update-rows": "2047\n", "update-strings": "2047\n",
    "read-projection": "150000\n", "update-projection": "524799\n", "update-select": "524799\n",
    "update-managed": "98306\n", "update-record": "1124\n", "update-tree": "3272\n",
    "runtime-effects": "count\nvalue\nmap\nmap\nmap\nfold\nfold\nfold\nvalue\nvalue\n39\n",
}


def compiler_artifact(repository):
    native = repository / "_build/default/bin/dark.exe"
    if native.is_file():
        return native
    # An explicitly supplied historical checkout may contain the old compiler.
    return repository / "bin/DarkCompiler/Debug/net11.0/DarkCompiler.dll"


def checked(command, cwd):
    result = subprocess.run(command, cwd=cwd, text=True, capture_output=True, timeout=180)
    if result.returncode:
        raise RuntimeError(f"{command} exited {result.returncode}: {result.stdout}{result.stderr}")
    return result


def allocation_samples(repository, command, source, expected, output):
    # The input and final fold are identical across samples. Separate the
    # first update (possibly shared) from steady-state changes to that path.
    text = source.read_text()
    invocation = "checkUpdates(1024s64, 100s64)"
    if text.count(invocation) != 1:
        raise RuntimeError(f"{source.name}: missing update count control")
    samples = {}
    calls = {}
    for iterations in (0, 1, 100):
        sample = output.with_suffix(f".{iterations}.dark")
        sample.write_text(text.replace(invocation, f"checkUpdates(1024s64, {iterations}s64)"))
        profiles = output.parent / f"{output.name}-{iterations}-profiles"
        profiles.mkdir()
        args = [str(sample) if arg == str(source) else arg for arg in command]
        checked(args + ["--profile", str(profiles)], repository)
        run = checked([str(output)], repository)
        if source.stem == "update-borrowed":
            # The original sum plus the replacement read from each result.
            answer = 524800 + iterations * (iterations + 1) // 2
        elif source.stem in ("update-exclusive", "update-exclusive-shared",
                              "update-scalar", "update-scalar-shared"):
            # Slot 10*(i-1) changes from 10*i-9 to i.
            original = 524800 * (2 if source.stem.endswith("-shared") else 1)
            answer = original - 9 * iterations * (iterations - 1) // 2
        elif source.stem in ("update-multi", "update-multi-tuple", "update-multi-shared"):
            # Every second write hits the list starting at 2 instead of 1.
            original = 1050624 + (524800 if source.stem.endswith("-shared") else 0)
            answer = original - 9 * iterations * (iterations - 1) // 2 - iterations // 2
        elif source.stem == "update-exclusive-skew":
            answer = 2048 - 2 * iterations + sum(i if i % 2 == 0 else -i for i in range(1, iterations + 1))
        elif source.stem == "update-fallback-invalid":
            answer = int(expected)
        elif source.stem == "update-swap":
            # One iteration returns the untouched second input, 2..1025.
            # Keep all sums six digits so output allocation cancels.
            answer = {0: 524800, 1: 525824, 100: int(expected)}[iterations]
        else:
            # With no updates slot 1 contains 2. Every nonempty run ends at 1.
            answer = int(expected) + (iterations == 0)
        if run.stdout != f"{answer}\n":
            raise RuntimeError(f"{sample.name}: unexpected result {run.stdout!r}")
        profile, = profiles.glob("*.jsonl")
        records = [json.loads(line) for line in profile.read_text().splitlines()]
        summary, = [record for record in records if record["kind"] == "slice"]
        samples[iterations] = summary["allocBytes"]
        calls[iterations] = {fn["fn"]: fn["calls"] for fn in summary["fns"]}
    # Even iterations of the branch workload perform a second update.
    updates = 150 if source.stem == "update-join" else 100
    return {
        "updates": updates,
        "profile_calls": calls,
        "allocated_bytes": samples,
        "first_update_bytes": samples[1] - samples[0],
        "subsequent_bytes_per_update": (samples[100] - samples[1]) / (updates - 1),
    }


def measure(repository, source, expected, target, output, native_runs, prepared, profile_updates, inline_updates):
    compiler = repository / "dark"
    # The CLI supports an explicit x86_64 target; ARM64 uses the host target.
    if target == "arm64" and (platform.system() != "Linux" or platform.machine() not in ("aarch64", "arm64")):
        raise RuntimeError("ARM64 measurements require a Linux ARM64 host")
    target_args = ["--target=linux-x86_64"] if target == "x86_64" else []
    command = [str(compiler), "--emit-result", *target_args, str(source), "-q", "-o", str(output)]
    if prepared:
        command[1:1] = ["--prepared-stdlib", str(prepared)]
    if (source.stem.startswith("update-") or source.stem == "read-projection") and not inline_updates:
        command.insert(1, "--disable-opt-inline")
    start = time.monotonic()
    checked(command, repository)
    compile_ms = (time.monotonic() - start) * 1000
    counter = repository / "benchmarks/infrastructure/qemu_instruction_count.sh"
    execution = checked([str(counter), target, str(output)], repository)
    if execution.stdout != expected:
        raise RuntimeError(f"{source.name}: expected {expected!r}, got {execution.stdout!r}")
    counts = re.findall(r"total insns: (\d+)", execution.stderr)
    if len(counts) != 1 or int(counts[0]) <= 0:
        raise RuntimeError(f"Expected one positive instruction count: {execution.stderr}")
    binary_bytes = output.stat().st_size
    native_ms = []
    host_arch = {"aarch64": "arm64", "arm64": "arm64", "x86_64": "x86_64"}.get(platform.machine())
    if platform.system() == "Linux" and host_arch == target:
        for _ in range(native_runs):
            start = time.monotonic()
            native = checked([str(output)], repository)
            native_ms.append((time.monotonic() - start) * 1000)
            if native.stdout != expected:
                raise RuntimeError(f"{source.name}: native output mismatch: {native.stdout!r}")
    samples = {}
    if profile_updates and source.stem in (
        "update-bulk", "update-prepend", "update-shared", "update-borrowed",
        "update-join", "update-swap", "update-mutual",
        "update-rows", "update-strings",
        "update-projection", "update-select",
        "update-exclusive", "update-exclusive-skew", "update-exclusive-shared",
        "update-scalar", "update-scalar-shared", "update-scalar-strings",
        "update-multi", "update-multi-tuple", "update-multi-shared",
        "update-fallback", "update-fallback-alias", "update-fallback-invalid", "update-fallback-rows",
    ):
        samples = allocation_samples(repository, command, source, expected, output)
    checked(command + ["--leak-check"], repository)
    leak = subprocess.run([str(counter), target, str(output)], cwd=repository, text=True, capture_output=True, timeout=30)
    leak_passed = leak.returncode == 0 and leak.stdout == expected and "leaks:" not in leak.stderr
    return {
        **samples,
        "instructions": int(counts[0]), "compile_ms": compile_ms, "binary_bytes": binary_bytes,
        "native_wall_ms": native_ms,
        "native_median_ms": statistics.median(native_ms) if native_ms else None,
        "leak_check_passed": leak_passed, "leak_check_exit_code": leak.returncode,
        "leak_check_stdout": leak.stdout, "leak_check_stderr": leak.stderr,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--target", choices=["arm64", "x86_64"], required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--cases", choices=list(CASES), nargs="+", default=list(CASES))
    parser.add_argument("--native-runs", type=int, default=5)
    parser.add_argument("--prepared-stdlib", type=Path, nargs=2, metavar=("BASELINE", "CANDIDATE"),
                        help="Use prepared libraries from the respective compiler builds")
    parser.add_argument("--inline-updates", action="store_true",
                        help="Use the normal inliner on the updates and read-projection")
    parser.add_argument("--profile-updates", action="store_true",
                        help="Measure incremental allocation at 0, 1 and 100 iterations on native ARM64 Linux")
    args = parser.parse_args()
    if args.profile_updates and args.target != "arm64":
        parser.error("--profile-updates requires native ARM64 Linux")
    if args.native_runs < 1:
        parser.error("--native-runs must be positive")
    roots = {"baseline": args.baseline.resolve(), "candidate": args.candidate.resolve()}
    sources = Path(__file__).resolve().parent
    prepared = dict(zip(roots, (path.resolve() for path in args.prepared_stdlib or [])))
    report = {"prepared": bool(prepared), "inline_updates": args.inline_updates, "target": args.target, "requested_cases": args.cases, "complete": False, "compilers": {}, "workloads": {}}
    for label, repository in roots.items():
        report["compilers"][label] = {
            "commit": checked(["git", "rev-parse", "HEAD"], repository).stdout.strip(),
            "dirty": bool(checked(["git", "status", "--porcelain"], repository).stdout),
            "compiler_sha256": hashlib.sha256(compiler_artifact(repository).read_bytes()).hexdigest(),
        }
    with tempfile.TemporaryDirectory(prefix="list-array-bench-") as temporary:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2) + "\n")
        for name in args.cases:
            expected = CASES[name]
            source = sources / f"{name}.dark"
            measurements = {
                label: measure(repository, source, expected, args.target, Path(temporary) / f"{label}-{name}",
                               args.native_runs, prepared.get(label), args.profile_updates, args.inline_updates)
                for label, repository in roots.items()
            }
            for label, repository in roots.items():
                assembly = compiler_artifact(repository)
                if hashlib.sha256(assembly.read_bytes()).hexdigest() != report["compilers"][label]["compiler_sha256"]:
                    raise RuntimeError(f"{label} compiler changed during measurement; rebuild before comparing")
            measurements["source_sha256"] = hashlib.sha256(source.read_bytes()).hexdigest()
            measurements["instruction_ratio"] = measurements["candidate"]["instructions"] / measurements["baseline"]["instructions"]
            report["workloads"][name] = measurements
            # Preserve completed evidence if a later compile or execution fails.
            args.output.write_text(json.dumps(report, indent=2) + "\n")
            print(f"{name}: ratio={measurements['instruction_ratio']:.6f}", flush=True)
            for label in roots:
                if not measurements[label]["leak_check_passed"]:
                    print(f"{name}: {label} leak check FAILED (exit {measurements[label]['leak_check_exit_code']})", flush=True)
    report["complete"] = True
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    # Baseline instruction measurements must succeed, but an existing baseline
    # instrumentation failure does not excuse a candidate failure or erase the
    # usable performance comparison. Always retain both statuses in the report.
    return 0 if all(case["candidate"]["leak_check_passed"] for case in report["workloads"].values()) else 1


if __name__ == "__main__":
    raise SystemExit(main())
