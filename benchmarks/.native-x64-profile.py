"""Capture comparable native x64 full-workload instruction profiles."""
import json
from pathlib import Path
import platform
import re
import subprocess
import sys

assert platform.machine() == "x86_64"
output = Path(sys.argv[1])
output.mkdir(parents=True, exist_ok=True)
names = ["nsieve", "huffman", "warden", "myers_diff"]
profiles = json.loads(Path("benchmarks/profiles.json").read_text())["workloads"]
if len(sys.argv) > 2:
    binaries = Path(sys.argv[2])
else:
    binaries = output / "binaries"
    subprocess.run([
        "benchmarks/infrastructure/build_dark_batch.sh",
        f"--output-dir={binaries}", *names,
    ], check=True)
counts = {}
for name in names:
    workload = profiles[name]["full"]
    binary = binaries / name / "dark/main"
    profile = output / f"{name}.cachegrind"
    result = subprocess.run([
        "valgrind", "--tool=cachegrind", "--cache-sim=no", "--branch-sim=no",
        f"--cachegrind-out-file={profile}", str(binary), *workload["args"],
    ], capture_output=True, check=True, timeout=120)
    assert result.stdout == workload["expected_stdout"].encode(), name
    (output / f"{name}.log").write_bytes(result.stderr)
    counts[name] = int(re.search(rb"I\s+refs:\s+([0-9,]+)", result.stderr)[1].replace(b",", b""))
    report = subprocess.check_output(["cg_annotate", "--threshold=0.5", str(profile)], text=True)
    (output / f"{name}.txt").write_text(report)
    print(f"{name}: {counts[name]:,} instructions", flush=True)
(output / "counts.json").write_text(json.dumps(counts, indent=2) + "\n")
