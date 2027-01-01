"""Watch the full ARM64 benchmark snapshots and merged performance wins on main."""

from __future__ import annotations

import io
import json
import math
import os
import re
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from itertools import zip_longest
from pathlib import Path

from benchmark_baseline import BenchmarkCount, TRACKS, compare_suites, load_snapshot
from benchmark_profiles import SUITES, problem_dirs
from benchmark_reports import documents
from reference_snapshots import audited, row_status

MAIN = "refs/remotes/origin/main"
TRACK = "arm64-full-cachegrind"
BASELINE = f"benchmarks/baselines/dark-{TRACK}.json"
WIN_LIMIT = 20
CATEGORIES = {"all": "All", **SUITES}
SHORT_NAMES = {"all": "All", "apps": "Apps", "components": "Components", "games": "Games", "micro": "Micro"}


@dataclass(frozen=True)
class Result:
    name: str
    dark: int
    rust: int | None
    roc: int | None
    suite: str
    rust_audited: bool


@dataclass(frozen=True)
class Win:
    merged: datetime
    pr: str
    overall: float
    name: str
    gain: float


@dataclass(frozen=True)
class Dashboard:
    revision: str
    results: list[Result]
    wins: list[Win]

    def select(self, category: str) -> Dashboard:
        if category == "all":
            return self
        rows = [row for row in self.results if row.suite == category]
        return Dashboard(self.revision, rows, self.wins)


def git(repo: Path, *args: str) -> bytes:
    return subprocess.run(["git", *args], cwd=repo, capture_output=True, check=True).stdout


def results(repo: Path, revision: str) -> list[Result]:
    # Validate workload and source hashes against the same commit, even in a dirty checkout.
    archive = git(repo, "archive", revision, "benchmarks/problems", "benchmarks/profiles.json",
                  "benchmarks/PARITY.json", "benchmarks/baselines", "benchmarks/references")
    with tempfile.TemporaryDirectory() as directory:
        with tarfile.open(fileobj=io.BytesIO(archive)) as files:
            files.extractall(directory, filter="data")
        root = Path(directory) / "benchmarks"
        dark = load_snapshot(Path(directory) / BASELINE, root, "dark", TRACKS[TRACK])
        stored = documents(root, TRACK)
        references = {}
        for language in ("rust", "roc"):
            document = stored.get(language, {})
            references[language] = {
                row["name"]: row["instructions"] for row in document.get("benchmarks", [])
                if row_status(root, document, row, "full") == "current"
            }
        paths = problem_dirs(root)
        return [
            Result(row.name, row.instructions, references["rust"].get(row.name),
                   references["roc"].get(row.name), paths[row.name].parent.name,
                   audited(root, row.name, "dark"))
            for row in sorted(dark.benchmarks, key=lambda row: row.name)
        ]


def recent_wins(repo: Path, revision: str) -> list[Win]:
    # Compare each landing with its actual first parent. A reset, direct push or
    # workload addition must never be credited to the next PR.
    history = git(repo, "log", "--first-parent", "--diff-filter=M", "--format=%H %ct %s",
                  revision, "--", BASELINE)
    wins = []
    for line in history.decode(errors="replace").splitlines():
        commit, timestamp, subject = line.split(" ", 2)
        match = re.search(r"^Merge pull request #(\d+)\b|\(#(\d+)\)$", subject)
        if not match:
            continue
        before = json.loads(git(repo, "show", f"{commit}^1:{BASELINE}"))
        after = json.loads(git(repo, "show", f"{commit}:{BASELINE}"))
        if (before["track"] != after["track"]
                or before["contract_sha256"] != after["contract_sha256"]):
            continue
        comparison = compare_suites(
            [BenchmarkCount(**row) for row in after["benchmarks"]],
            [BenchmarkCount(**row) for row in before["benchmarks"]],
        )
        if comparison.decision == "improved":
            best = min(comparison.rows, key=lambda row: row.percentage_delta)
            wins.append(Win(datetime.fromtimestamp(int(timestamp), timezone.utc),
                            "#" + (match[1] or match[2]), (1 - comparison.ratio) * 100,
                            best.name, -best.percentage_delta))
            if len(wins) == WIN_LIMIT:
                break
    return wins


def read_main(repo: Path, previous: Dashboard | None) -> Dashboard:
    revision = git(repo, "rev-parse", "--verify", MAIN).decode().strip()
    if previous and previous.revision == revision:
        return previous
    return Dashboard(revision, results(repo, revision), recent_wins(repo, revision))


def count_text(count: int, compact: bool) -> str:
    if compact:
        for unit, scale in (("G", 10**9), ("M", 10**6), ("k", 1000)):
            if count >= scale:
                return f"{count / scale:.{int(count < 100 * scale)}f}{unit}"
    return f"{count:,}"


def ratio_text(count: int, reference: int | None, compact: bool) -> str:
    if reference is None:
        return "—"
    ratio = count / reference
    return f"{ratio:.{2 if compact and ratio >= 10 else 3}f}×"


def percent(value: float) -> str:
    return "<0.01%" if value < 0.01 else f"{value:.2f}%"


def categories(data: Dashboard, width: int, selected: str, show_means: bool) -> list[str]:
    """Keep the suite comparison fixed while the workload column is filtered."""
    names = CATEGORIES if width >= 117 else SHORT_NAMES
    lines = ["Category  "]
    if show_means:
        lines.extend(["Dark/Rust ", "Dark/Roc  "])
    sizes = [len(name) + 8 for name in names.values()]
    extra = max(0, (width - 10 - sum(sizes)) // len(sizes))
    for i, category in enumerate(CATEGORIES):
        name = names[category]
        group = data.select(category).results
        size = sizes[i] + extra
        label = f"{i} {name} {len(group)}"
        lines[0] += (f"[{label}]" if category == selected else label).center(size)
        if show_means:
            for j, language in enumerate(("rust", "roc"), 1):
                pairs = [(row.dark, getattr(row, language)) for row in group
                         if language != "rust" or row.rust_audited]
                value = "—"
                if pairs and all(reference for _, reference in pairs):
                    mean = statistics.geometric_mean(dark / reference for dark, reference in pairs)
                    value = f"{mean:.3f}×"
                lines[j] += value.center(size)
    return [line.rstrip() for line in lines]


def table(data: Dashboard, width: int, height: int, page: int) -> list[str]:
    """Build the same two-column table for the live screen and plain output."""
    compact = width < 96
    gap = " " * (1 if compact else min(4, 1 + (width - 96) // 7))
    left = [15, 5, 6, 6] if compact else [15, 11, 7, 7]
    right = [5, 5, 7, 15, 6] if compact else [11, 6, 7, 15, 7]
    date = "%m-%d"
    if width >= 86:
        date, right[0] = "%m-%d %H:%M", 11
    if width >= 122:
        date, right[0] = "%Y-%m-%d %H:%M", 16

    def columns(fields, sizes, aligned_left):
        cells = []
        for i, (value, size) in enumerate(zip(fields, sizes)):
            if len(value) > size:
                value = value[:size - 1] + "…"
            cells.append(value.ljust(size) if i in aligned_left else value.rjust(size))
        return gap.join(cells)

    def visible(items):
        start = (page % max(1, math.ceil(len(items) / height))) * height
        return items[start:start + height]

    benchmarks = [
        f"{len(data.results)} BENCHMARKS  ·  lower is better",
        columns(["Benchmark", "Dark", "/Rust", "/Roc"], left, {0}),
    ]
    wins = [
        f"LATEST {len(data.wins)} PR WINS  ·  instructions saved",
        columns(["UTC" if width < 86 else "Merged UTC", "PR", "Overall", "Best benchmark", "Gain"],
                right, {0, 3}),
    ]
    for row in visible(data.results):
        benchmarks.append(columns([
            row.name, count_text(row.dark, compact),
            ratio_text(row.dark, row.rust, compact), ratio_text(row.dark, row.roc, compact),
        ], left, {0}))
    for win in visible(data.wins):
        wins.append(columns([
            win.merged.strftime(date), win.pr, percent(win.overall), win.name, percent(win.gain),
        ], right, {0, 3}))
    if not data.wins:
        wins.append("No comparable PRs in local history")
    divider = sum(left) + len(gap) * 3
    return [f"{one:<{divider}} │ {two}".rstrip()
            for one, two in zip_longest(benchmarks, wins, fillvalue="")]


def start_fetch(repo: Path) -> subprocess.Popen:
    return subprocess.Popen(
        ["git", "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-auto-maintenance",
         "--no-recurse-submodules", "origin", f"refs/heads/main:{MAIN}"],
        cwd=repo, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
    )


def heading(data: Dashboard, status: str) -> str:
    return f"DARK  ·  origin/main {data.revision[:8]}  ·  ARM64 full instructions  ·  {status}"


def run(repo: Path, args) -> int:
    interactive = sys.stdin.isatty() and sys.stdout.isatty() and os.getenv("TERM") not in (None, "dumb")
    if args.once or not interactive:
        status = "local"
        if not args.offline:
            with start_fetch(repo) as fetch:
                try:
                    fetch.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    fetch.kill()
                    fetch.wait()
                status = "fetch failed, cached" if fetch.returncode else "updated"
        data = read_main(repo, None)
        print(heading(data, status))
        width = shutil.get_terminal_size().columns if sys.stdout.isatty() else 124
        print("\n".join(categories(data, width, "all", True)))
        print("\n".join(table(data, width, max(len(data.results), WIN_LIMIT), 0)))
        return 0

    import curses
    try:
        curses.wrapper(watch, repo, args)
    except KeyboardInterrupt:
        pass
    return 0


def watch(screen, repo: Path, args) -> None:
    import curses

    if curses.has_colors():
        curses.use_default_colors()
        for i, color in enumerate((curses.COLOR_CYAN, curses.COLOR_GREEN, curses.COLOR_YELLOW), 1):
            curses.init_pair(i, color, -1)
    try:
        curses.curs_set(0)
    except curses.error:
        pass

    def draw(y, text, style=0):
        limit = width - int(y == rows - 1)
        screen.addnstr(y, 0, text, limit, style)
        if style or not curses.has_colors():
            return
        for match in re.finditer(r"#\d+|<?[\d.]+[%×]", text[:limit]):
            token = match[0]
            if token.startswith("#"):
                color = 1
            elif token.endswith("%") or float(token[:-1]) < 1:
                color = 2
            else:
                color = 3
            screen.chgat(y, match.start(), len(token), curses.color_pair(color))

    data = fetch = None
    status = "local"
    next_check = 0
    page = 0
    category = "all"
    paused = False
    rotate = time.monotonic() + 12
    try:
        while True:
            now = time.monotonic()
            refresh = False
            if now >= next_check and fetch is None:
                if args.offline:
                    status = "local"
                    refresh = True
                else:
                    fetch = start_fetch(repo)
                    deadline = now + 20
                    refresh = data is None  # Show cached results while the first fetch runs.
            if fetch:
                if now >= deadline and fetch.poll() is None:
                    fetch.kill()
                    fetch.wait()
                if fetch.poll() is not None:
                    status = "fetch failed" if fetch.returncode else time.strftime("checked %H:%M")
                    fetch = None
                    refresh = True
            if refresh:
                try:
                    data = read_main(repo, data)
                except (OSError, ValueError, subprocess.SubprocessError, tarfile.TarError) as error:
                    status = f"read failed: {error}"
                next_check = now + args.interval

            rows, width = screen.getmaxyx()
            # Keep all 20 wins visible on a standard 24-line screen.
            compact = rows < WIN_LIMIT + 5
            strip = categories(data, width, category, rows >= WIN_LIMIT + 7) if data else []
            headers = 1 if compact else 2
            height = max(1, rows - len(strip) - headers - 2)
            pages = 1
            if data:
                current = data.select(category)
                pages = max(1, math.ceil(max(len(current.results), len(current.wins)) / height))
            if not paused and now >= rotate:
                page += 1
                rotate = now + 12
            page %= pages
            screen.erase()
            if width < 80 or rows < 6:
                draw(0, "Resize to at least 80 × 6  ·  q quit")
            elif data is None:
                draw(0, "Fetching origin/main…" if fetch else status)
                draw(1, "r retry  ·  q quit")
            else:
                draw(0, heading(data, "fetching…" if fetch else status), curses.A_REVERSE | curses.A_BOLD)
                for i, line in enumerate(strip, 1):
                    draw(i, line, curses.A_BOLD if i == 1 else 0)
                lines = table(current, width, height, page)
                for i, line in enumerate(lines[1:] if compact else lines):
                    draw(i + 1 + len(strip), line, curses.A_BOLD if i < headers else 0)
                footer = "0-4 filter  ·  r refresh  ·  q quit"
                if pages > 1:
                    mode = "resume" if paused else "pause"
                    footer = f"{page + 1}/{pages}  ·  ← → page  ·  space {mode}  ·  {footer}"
                draw(rows - 1, footer, curses.A_DIM)
            screen.refresh()
            wake = min(next_check, rotate) if pages > 1 and not paused else next_check
            screen.timeout(250 if fetch else max(1, int((wake - now) * 1000)))
            key = screen.getch()
            if key in (ord("q"), 27):
                return
            if key == ord("r") and not fetch:
                next_check = 0
            if ord("0") <= key < ord("0") + len(CATEGORIES):
                category = tuple(CATEGORIES)[key - ord("0")]
                page = 0
                rotate = time.monotonic() + 12
            if key == ord(" "):
                paused = not paused
                rotate = time.monotonic() + 12
            if key in (curses.KEY_LEFT, curses.KEY_PPAGE, curses.KEY_RIGHT, curses.KEY_NPAGE):
                page += -1 if key in (curses.KEY_LEFT, curses.KEY_PPAGE) else 1
                rotate = time.monotonic() + 12
    finally:
        if fetch:
            fetch.terminate()
            fetch.wait()
