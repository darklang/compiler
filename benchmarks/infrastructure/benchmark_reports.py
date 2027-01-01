"""Deterministic comparison reports generated only from stored measurements."""

from __future__ import annotations

import math
from pathlib import Path

from benchmark_baseline import TRACKS, atomic_write_text, contract_digest
from benchmark_profiles import SUITES, load_profile, suite_groups
from reference_snapshots import (
    LANGUAGES, applications, audited, diagnostic_inputs, read_json, reference_path, row_status, source_path, validate_reference,
)


def markdown(value: object) -> str:
    return str(value).replace("|", "\\|").replace("\n", " ").replace("\r", " ")


def table(headers: list[str], rows: list[list[object]],
          right_aligned: tuple[int, ...] = ()) -> list[str]:
    cells = [[markdown(cell) for cell in row] for row in [headers, *rows]]
    widths = [max(3, *(len(cell) for cell in column))
              for column in zip(*cells, strict=True)]

    def render(row: list[str]) -> str:
        return "| " + " | ".join(
            cell.rjust(width) if index in right_aligned else cell.ljust(width)
            for index, (cell, width) in enumerate(zip(row, widths, strict=True))
        ) + " |"

    separators = ["-" * (width - 1) + ":" if index in right_aligned else "-" * width
                  for index, width in enumerate(widths)]
    return [render(cells[0]), render(separators), *(render(row) for row in cells[1:])]


def canonical_document(root: Path, path: Path) -> dict:
    document = read_json(path)
    if document.get("schema_version") != 2 or document.get("language") not in {"dark", "rust"}:
        raise ValueError(f"{path}: unsupported canonical snapshot")
    rows = document.get("benchmarks")
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise ValueError(f"{path}: malformed canonical rows")
    converted = {**document, "schema_version": 1,
                 "version": document.get("compiler", {}).get("commit", "unknown"),
                 "benchmarks": [{**row, "output_valid": True} for row in rows]}
    validate_reference(converted)
    return converted


def documents(root: Path, track: str) -> dict[str, dict]:
    result = {}
    for language in LANGUAGES:
        reference = reference_path(root, track, language)
        canonical = root / "baselines" / f"{language}-{track}.json"
        if language == "dark" and canonical.is_file():
            result[language] = canonical_document(root, canonical)
        elif reference.is_file():
            document = read_json(reference)
            validate_reference(document)
            if document["language"] != language or document["track"]["id"] != track:
                raise ValueError(f"{reference}: snapshot identity disagrees with its path")
            result[language] = document
        elif language == "rust" and canonical.is_file():
            result[language] = canonical_document(root, canonical)
        if language in result and (result[language]["language"] != language
                                   or result[language]["track"]["id"] != track):
            raise ValueError(f"{canonical}: canonical snapshot identity disagrees with its path")
    return result


def multiplier(counts: dict[str, int], rust: dict[str, int], names: list[str]) -> str:
    ratio = math.exp(math.fsum(math.log(counts[name] / rust[name]) for name in names) / len(names))
    return f"{ratio:.3f}x"


def report_for_track(root: Path, track_id: str) -> tuple[str, dict[str, str]]:
    track = TRACKS[track_id]
    names = load_profile(root, track.profile, track.architecture)
    stored = documents(root, track_id)
    languages = list(LANGUAGES)
    values: dict[str, dict[str, int]] = {}
    statuses: dict[str, dict[str, str]] = {}
    rows_by_language = {}
    for language in languages:
        document = stored.get(language)
        rows = {row["name"]: row for row in document["benchmarks"]} if document else {}
        rows_by_language[language] = rows
        values[language] = {}
        statuses[language] = {}
        for name in names:
            row = rows.get(name)
            if row is None:
                status = ("not measured" if source_path(root, name, language).is_file()
                          else "missing implementation")
            else:
                status = row_status(root, document, row, track.profile)
            statuses[language][name] = status
            if status == "current":
                values[language][name] = row["instructions"]
    lines = [f"# {track_id} comparison", "",
             f"Architecture: `{track.architecture}`. Profile: `{track.profile}`.", "",
             f"Measurement policy: `{track.measurement_policy}`.", "",
             f"Current workload contract: `{contract_digest(root, track.profile, track.architecture)}`.", "",
             "Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.", "",
             "Snapshots are independent. Stale values are retained for provenance and excluded from ratios.", ""]
    groups = suite_groups(root, names)
    headline = {}
    for suite, group in groups.items():
        complete = all(name in values[language] and audited(root, name, language)
                       for name in group for language in ("dark", "rust"))
        headline[suite] = multiplier(values["dark"], values["rust"], group) if complete else "unavailable"
    lines.extend(["## Darklang instructions relative to Rust", "",
                  "Applications are the primary comparison. Each row uses the geometric mean of audited ratios.", ""])
    lines.extend(table(["Suite", "Workloads", "Darklang / Rust", "Included programs"], [
        [SUITES[suite], len(group), headline[suite], ", ".join(f"`{name}`" for name in group)]
        for suite, group in groups.items()
    ], (1, 2)))
    lines.extend(["", "## Stored versions and coverage", ""])
    metadata = []
    for language in languages:
        document = stored.get(language, {})
        valid = values[language]
        reviewed = sum(audited(root, name, language) for name in valid)
        metadata.append([LANGUAGES[language], document.get("version", "not recorded"),
                         document.get("generated_at", "not recorded"),
                         f"{len(valid)}/{len(names)}", f"{reviewed}/{len(valid)}",
                         ", ".join(document.get("build_flags", [])) or "not recorded",
                         ", ".join(document.get("runtime_flags", [])) or "not recorded"])
    lines.extend(table(["Language", "Version / compiler commit", "Measured", "Current rows",
                        "Audited current rows", "Build flags", "Runtime flags"], metadata))
    for language, document in stored.items():
        if document.get("provenance"):
            lines.extend(["", f'{LANGUAGES[language]} provenance: {markdown(document["provenance"])}'])
    lines.extend(["", "Audited means the implementation's algorithm and source have a current reviewed parity contract.",
                  "Output validation alone does not establish algorithm parity.", "", "## Absolute instructions", ""])
    absolute = []
    ratios = []
    for name in names:
        cells: list[object] = [name]
        ratio_cells: list[object] = [name]
        for language in languages:
            row = rows_by_language[language].get(name)
            status = statuses[language][name]
            cells.append(f'{row["instructions"]:,}' if status == "current" else
                         f'{row["instructions"]:,} ({status})' if row else status)
            rust = values["rust"].get(name)
            count = values[language].get(name)
            ratio_cells.append(f"{count / rust:.3f}x" if count and rust else "unavailable")
        absolute.append(cells)
        ratios.append(ratio_cells)
    headers = ["Benchmark", *(LANGUAGES[language] for language in languages)]
    lines.extend(table(headers, absolute, tuple(range(1, len(headers)))))
    lines.extend(["", "## Instructions relative to Rust", "",
                  "Ratios for unaudited implementations are informational comparisons of validated output.", ""])
    lines.extend(table(headers, ratios, tuple(range(1, len(headers)))))
    comparisons = [(SUITES[suite], group) for suite, group in groups.items()]
    comparisons.append((f"All {len(names)} workloads (historical comparison)", names))
    lines.extend(["", "## Aggregate comparisons", "",
                  "Fixed workload sets keep averages comparable as language coverage grows.",
                  "Geometric means are informational unless every included row is audited.", ""])
    for label, group in comparisons:
        if not group:
            continue
        lines.extend([f"### {label}", "",
                      ", ".join(f"`{name}`" for name in group) + ".", ""])
        summary = []
        rust_complete = all(name in values["rust"] for name in group)
        for language in languages:
            coverage = sum(name in values[language] for name in group)
            complete = rust_complete and coverage == len(group)
            if complete:
                ratio_text = multiplier(values[language], values["rust"], group)
                instruction_text = f"{sum(values[language][name] for name in group):,}"
                parity = "audited" if all(audited(root, name, language) for name in group) else "unaudited"
            else:
                ratio_text, instruction_text, parity = "unavailable", "unavailable", "incomplete"
            summary.append([LANGUAGES[language], ratio_text, instruction_text,
                            f"{coverage}/{len(group)}", parity])
        lines.extend(table(["Language", "Instructions / Rust", "Total instructions", "Current rows", "Parity"], summary, (1, 2, 3)))
        lines.append("")
    return "\n".join(lines).rstrip() + "\n", headline


def diagnostic_table(root: Path, snapshot: dict) -> list[str]:
    track = TRACKS.get(snapshot.get("track"))
    counts = snapshot.get("benchmarks")
    if (snapshot.get("schema_version") != 1 or not track or track.backend != "cachegrind"
            or snapshot.get("measurement_policy") != track.measurement_policy or not isinstance(counts, dict)):
        raise ValueError("invalid diagnostic snapshot or measurement policy")
    inputs = diagnostic_inputs(root, track.profile)
    rows = []
    for suite, names in suite_groups(root, list(inputs)).items():
        for name in names:
            measured = counts.get(name, {})
            if not isinstance(measured, dict):
                raise ValueError(f"{name}: malformed diagnostic measurement")
            values = {}
            display = []
            roc_recorded = "roc_version" in snapshot and "roc_sha256" in measured
            for lang in ("dark", "rust", "roc"):
                count = measured.get(lang)
                key = f"{lang}_sha256"
                if not measured or (lang == "roc" and not roc_recorded):
                    display.append("missing")
                elif type(count) is not int or count <= 0:
                    raise ValueError(f"{name}: expected a positive {lang} instruction count")
                elif (measured.get("workload_sha256") != inputs[name]["workload_sha256"]
                      or key not in inputs[name] or measured.get(key) != inputs[name][key]):
                    display.append("stale")
                else:
                    values[lang] = count
                    display.append(f"{count:,}")
            ratios = [f"{values['dark'] / values[lang]:.3f}×"
                      if "dark" in values and lang in values else "—" for lang in ("rust", "roc")]
            rows.append([SUITES[suite], name, *display, *ratios])
    return table(["Suite", "Workload", "Dark", "Rust", "Roc", "Dark / Rust", "Dark / Roc"],
                 rows, (2, 3, 4, 5, 6))


def application_counts(root: Path, track: str) -> dict[str, dict[str, int]]:
    """Read only matching, validated application measurements on this track."""
    path = reference_path(root, track, "applications")
    if not path.exists():
        return {}
    pair = read_json(path)
    names = applications(root)
    counts = {}
    for language in ("dark", "rust"):
        document = pair.get(language, {})
        validate_reference(document)
        if document["track"]["id"] != track or document["language"] != language:
            raise ValueError(f"{path}: incorrect application measurement identity")
        counts[language] = {
            row["name"]: row["instructions"] for row in document["benchmarks"]
            if row["name"] in names
            and row_status(root, document, row, TRACKS[track].profile) == "current"
        }
    return counts


def application_table(root: Path, track: str, counts: dict) -> list[str]:
    names = applications(root)
    reviewed = {name for name in names if audited(root, name, "dark", TRACKS[track].profile)}
    rows = []
    for name in names:
        dark, rust = counts["dark"].get(name), counts["rust"].get(name)
        review = "audited" if name in reviewed else "informational"
        rows.append([f"`{name}`", f"{dark:,}" if dark else "unavailable",
                     f"{rust:,}" if rust else "unavailable",
                     f"{dark / rust:.3f}x" if dark and rust else "unavailable", review])
    if names and set(names) == reviewed == counts["dark"].keys() == counts["rust"].keys():
        rows.append(["Geometric mean", "", "", multiplier(counts["dark"], counts["rust"], names), "audited"])
    pair = read_json(reference_path(root, track, "applications"))
    return [f"### [Applications · {track}](references/{track}/applications.json)", "",
            f'Measured with Dark `{pair["dark"]["version"][:9]}` and `{pair["rust"]["version"]}`.', "",
            *table(["Program", "Dark instructions", "Rust instructions", "Dark / Rust", "Parity"],
                   rows, (1, 2, 3)), ""]


def server_table(result: dict) -> list[str]:
    """Pair only validated, same-run throughput measurements."""
    rows = []
    for path, depth in (("/plaintext", 16), ("/json", 1)):
        workload = result.get("workloads", {}).get(path, {})
        if workload.get("pipeline") != depth or workload.get("connections", 0) <= 0:
            raise ValueError(f"{path}: invalid HTTP load configuration")
        dark, axum = workload.get("dark", {}), workload.get("axum", {})
        for run in (dark, axum):
            if (run.get("errors") != 0 or run.get("requests", 0) <= 0
                    or not 0 < run.get("rps", 0) < math.inf or not 0 <= run.get("p99_ms", -1) < math.inf):
                raise ValueError(f"{path}: invalid HTTP measurement")
        rows.append([f"`GET {path}`", workload["connections"], workload["pipeline"],
                     f'{dark["rps"]:,.1f}', f'{axum["rps"]:,.1f}', f'{dark["rps"] / axum["rps"]:.3f}x',
                     f'{dark["p99_ms"]:.2f}', f'{axum["p99_ms"]:.2f}'])
    return table(["Workload", "Connections", "Pipeline", "Dark req/s", "Axum req/s", "Dark / Axum",
                  "Dark p99 ms", "Axum p99 ms"], rows, tuple(range(1, 8)))


def report_outputs(root: Path) -> dict[Path, str]:
    tracks = {path.parent.name for path in (root / "references").glob("*/*.json")}
    for path in (root / "baselines").glob("dark-*.json"):
        tracks.add(path.stem.removeprefix("dark-"))
    unknown = tracks - TRACKS.keys()
    if unknown:
        raise ValueError(f"unsupported report tracks: {', '.join(sorted(unknown))}")
    output = {}
    index = ["# Benchmark Results", "", "Generated by `./benchmarks/bench report` from stored measurements.", "",
             "Each regression report compares Darklang with Rust, Haskell, Python, Node, Roc, OCaml 5, Koka, and the Darklang interpreter.", "",
             "Reference upgrades do not change Darklang's regression baselines.", ""]
    baseline_index = ["# Benchmark References", "", "Independent stored reference measurements, including version and workload provenance.", ""]
    full_results = {}
    app_results = []
    links = []
    for track in sorted(tracks):
        path = root / "reports" / f"{track}.md"
        output[path], headline = report_for_track(root, track)
        counts = application_counts(root, track)
        if counts:
            app_results.extend(application_table(root, track, counts))
        if TRACKS[track].profile == "full":
            full_results[TRACKS[track].architecture] = headline
        links.append(f"- [{track}](reports/{track}.md)")
        for language in LANGUAGES:
            reference = reference_path(root, track, language)
            if reference.is_file():
                baseline_index.append(f"- [{LANGUAGES[language]} / {track}]({reference.relative_to(root).as_posix()})")
    if app_results:
        index.extend(["## Applications relative to Rust", "",
                      "Lower instruction ratios are better. The full profile is the primary comparison.",
                      "Informational pairs await human review and are excluded from averages.", "", *app_results])
    if full_results:
        groups = suite_groups(root, load_profile(root, "full"))
        index.extend(["## Regression profile relative to Rust", "",
                      "The fixed regression profile shows each suite’s geometric mean of audited Cachegrind ratios.",
                      "Lower is better. These ratios do not measure elapsed time.", ""])
        index.extend(table(["Suite", "Workloads", *full_results], [
            [SUITES[suite], len(group), *(values[suite] for values in full_results.values())]
            for suite, group in groups.items()
        ], tuple(range(1, len(full_results) + 2))))
        if "apps" in groups:
            index.extend(["", "Regression profile applications include " + ", ".join(f"`{name}`" for name in groups["apps"]) + ".",
                          "This profile uses independent Rust references. See each track for compiler versions."])
        index.extend(["", "See the [suite definitions](problems/README.md) and individual results below.", ""])
    index.extend(links)
    for path in sorted((root / "diagnostics").glob("*.json")):
        snapshot = read_json(path)
        if snapshot.get("track") != path.stem:
            raise ValueError(f"{path}: diagnostic track mismatch")
        index.extend(["", f"## Diagnostic comparisons · [{path.stem}](diagnostics/{path.name})", "",
                      "Each count includes startup, input preparation and one execution. The runner checks the measured stdout.",
                      "These ratios stay outside the scored averages. Dark and Roc implement the application features used here. The Rust crates support additional features.",
                      "See [workload details and comparison limits](IMPLEMENTATIONS.md#diagnostic-workloads).", ""])
        index.extend(diagnostic_table(root, snapshot))
    servers = sorted((root / "server").glob("results-*.json"))
    if servers:
        index.extend(["", "## HTTP throughput relative to Rust", "",
                      "Local [TechEmpower workloads](server/README.md) with one CPU per server.",
                      "Higher req/s is better. The ratio compares throughput. These runs have no official ranking."])
        for path in servers:
            result = read_json(path)
            arch = path.stem.removeprefix("results-")
            index.extend(["", f'### {arch} · {result["seconds"]} seconds per run', "",
                          f'[Measured {result["measured"]}](server/{path.name})', "", *server_table(result)])
    index.extend(["", "Run `./benchmarks/bench status` for coverage and stale measurements."])
    output[root / "RESULTS.md"] = "\n".join(index) + "\n"
    output[root / "BASELINES.md"] = "\n".join(baseline_index) + "\n"
    # Keep the existing x86_64 report and JSON consumers current as well.
    qemu = "x86_64-quick-qemu"
    dark = root / "baselines" / f"dark-{qemu}.json"
    rust = root / "baselines" / f"rust-{qemu}.json"
    if (dark.is_file() and rust.is_file()
            and read_json(dark).get("contract_sha256") == contract_digest(root, "quick", TRACKS[qemu].architecture)
            and read_json(rust).get("contract_sha256") == contract_digest(root, "quick", TRACKS[qemu].architecture)):
        from benchmark_baseline import load_snapshot
        from x86_64_reports import render_results
        import json

        dark_snapshot = load_snapshot(dark, root, "dark", TRACKS[qemu])
        rust_snapshot = load_snapshot(rust, root, "rust", TRACKS[qemu])
        payload, rendered = render_results(dark_snapshot, rust_snapshot)
        output[root / "RESULTS.x86_64.md"] = rendered
        output[root / "RESULTS.x86_64.json"] = json.dumps(payload, indent=2) + "\n"
    return output


def generate_reports(root: Path, check: bool = False) -> list[Path]:
    output = report_outputs(root)
    obsolete = set((root / "reports").glob("*.md")) - output.keys()
    changed = [path for path, contents in output.items()
               if not path.is_file() or path.read_text() != contents] + sorted(obsolete)
    if not check:
        for path in changed:
            if path in output:
                atomic_write_text(path, output[path])
            else:
                path.unlink()
    return changed
