"""Profile full host tests for human verification of compiler work reductions."""

from collections import Counter
import json
import math
from pathlib import Path
import re


TARGETS = {
    "suite-passes": "repeated compiler analysis, lowering and code generation across the suite",
    "suite-setup": "unnecessary work in test and library setup or preparation",
    "suite-runner": "redundant runner work, executable construction and test execution overhead",
}
MANUAL = "Human verification required for test-suite speedups, coverage and work removed"


def command(directory):
    return ["./run-tests", "--ai", f"--timings-json={directory / 'timings.json'}",
            f"--results-json={directory / 'results.json'}"]


def profile(directory):
    timings = json.loads((directory / "timings.json").read_text())
    results = json.loads((directory / "results.json").read_text())
    summary = timings["summary"]
    if (results["mode"] != "execution" or results["filter"] or not results["tests"]
            or summary["failed"] or not summary["passed"] or summary["passed"] != summary["total"]
            or not math.isfinite(summary["total_ms"]) or summary["total_ms"] <= 0):
        raise ValueError("Expected a complete passing host suite")
    # Imported known failures have individual rows too. Preserve every case
    # and every passing outcome, allowing new tests and fixes to old failures.
    cases, passing = Counter(), Counter()
    for test in results["tests"]:
        case = (test["source_file"], re.sub(r"^L[0-9]+: ", "", test["name"]))
        cases[case] += 1
        if test["status"] == "pass":
            passing[case] += 1
    return summary, results["target"], cases, passing, timings["passes"]


def compare(parent, candidate):
    old, host, cases, passing, phases = profile(parent)
    new, target, current, passed, updated = profile(candidate)
    if (target != host or old["e2e_batch_size"] != new["e2e_batch_size"]
            or cases - current or passing - passed or new["total"] < old["total"]
            or new["e2e_logical_tests"] < old["e2e_logical_tests"]):
        raise ValueError("Test target, batch size, coverage or passing outcomes changed")
    by_name = {p["name"]: p for p in updated}
    hottest = sorted(phases, key=lambda p: p["elapsed_ms"], reverse=True)[:8]
    return dict(host=host, before=old, after=new,
                phases=[[p, by_name.get(p["name"])] for p in hottest])


def times(data):
    return tuple(round(data[side]["total_ms"] * 1e6) for side in ("before", "after"))


def summary(before, after):
    return f"Tests {before/1e9:.2f} → {after/1e9:.2f} s ({after/before-1:+.2%})"


def report(data):
    lines = [f"{summary(*times(data))} · {data['host']} · one full run per revision"]
    for field, label in [("passed", "Passed"), ("e2e_logical_tests", "Logical E2E tests"),
                         ("e2e_physical_executions", "Physical executions"), ("e2e_batch_splits", "Batch splits")]:
        lines.append(f"- {label} · {data['before'][field]:,} → {data['after'][field]:,}")
    lines.append("\nLargest parent phases (elapsed ms / invocations, may overlap)\n")

    def phase(p):
        return f"{p['elapsed_ms']:.1f} / {p['invocations']:,}" if p else "unreported"

    for old, new in data["phases"]:
        lines.append(f"- {old['name']} · {phase(old)} → {phase(new)}")
    return "\n".join(lines)


def evidence(db, base, head, target):
    row = db.execute("SELECT samples FROM compile_times WHERE base=? AND head=? AND target=?",
                     (base, head, target)).fetchone()
    if not row:
        raise ValueError(f"No verified suite profile for {target} at {head[:9]}")
    return json.loads(row[0])


def brief(target):
    return f"""Reduce the time of the complete host test suite by removing work.
Investigate {TARGETS[target]}. Start with the full ./run-tests --ai
--timings-json=TestResults/ai/suite.json profile. Follow
docs/contributing/compile-time-optimization.md and inspect prior speedups.
Rank phases by total time, invocation count and cost per call. Do not sum
nested phases. Find a general cause, such as traversals performed even when
a transformation cannot apply. Demonstrate less work with before/after counts
(visits, allocations, calls or executions) and repeated focused measurements.
Do not add parallelism, concurrency, caching, memoization or persisted reuse.
Do not change the workload, test selection, default batch settings, diagnostics,
assertions, validation or generated-code quality to obtain a speedup.
Verify compares the full parent and candidate suite, coverage and hot phases.
Report test time, work removed, independent examples, noise and reproduction
commands. No timing threshold grants approval. Stop at publication for explicit
human verification of this revision. Never approve or enqueue it yourself."""
