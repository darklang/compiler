#!/usr/bin/env python3
"""Reject integration candidates that alter Darklang benchmark problem sources."""

from __future__ import annotations

import argparse
import hashlib
import re
import subprocess
from pathlib import Path


# The reviewed parenthesized-call migration across the 29 canonical programs.
# The raw diff includes every path, mode, and full before/after blob ID.
REVIEWED_CALL_SYNTAX_DIFF = "281b3d745ce62f6baf4f37310a982e1edb822cf90ece4108ade86a2d440c2298"
# The reviewed migration to explicit integer widths in the same 29 programs.
REVIEWED_INTEGER_SUFFIX_DIFF = "e4352dcf4ad3268715e31451c897720efb699fb91d7c1966da0706b272bb6785"
# The reviewed migration of spaced constructor patterns to parenthesized fields.
REVIEWED_CONSTRUCTOR_PATTERN_DIFF = "e416151ae88c342e88e3dbb4b0a82b11d9ae86eb85cb8b8f26f8509173802678"
# The reviewed migration from formatted strings to Int64 Dict keys in five workloads.
REVIEWED_INTEGER_DICT_KEY_DIFF = "9b71eaba184342f68d6f104dd94030587c333b225d8b0a68bfb22bbaf3648ec5"
# The reviewed migration of legacy collection calls to their shared APIs.
REVIEWED_COLLECTION_NAMES_DIFF = "a3f9ca8881460d79ced6b5eb686a20942b3501b7830226ecf91ec29d78d8d30a"
# The reviewed collection, numeric, and text API migrations together.
REVIEWED_SHARED_STDLIB_NAMES_DIFF = "58411fcbf7cb17fb5cc53be0f27b3bd4b50930e6254dfbb8b2811d23c9fedde5"
# The reviewed shared names including the Float64 Negate trait migration.
REVIEWED_SHARED_STDLIB_TRAITS_DIFF = "c9740c6446b3dbda6f09199af927820f47ec1b114eb60221707f0d1a96dd499d"
# The reviewed shared API substitutions rebased onto the constructor and integer key migrations.
REVIEWED_REBASED_STDLIB_TRAITS_DIFF = "0ce178df3873864fbc8603a924f5d32aa52650f40c80857371382d165c8c6bb8"
# The reviewed use of public List.setAt in Fannkuch and Spectral Norm.
REVIEWED_LIST_SET_AT_DIFF = "c92e8601138ca3f71e992b1fa7be65d6a28fc1be42c96d8321e80378ad9472f2"
# The reviewed Fannkuch prefix swaps and Spectral Norm row folds.
REVIEWED_LIST_SWAPS_AND_FOLDS_DIFF = "bcce2296f341db0a0a01132d6aae338646282a7d785db42a946e6cf221bb123c"
# The reviewed rollback of Fannkuch prefix swaps to the original list traversal.
REVIEWED_FANNKUCH_PREFIX_RESTORE_DIFF = "d5cdf52db97770e467d402272f3fb6b7cf6a95873720377b33bce15ff34fef3a"
# The exact relocation of the 29 unchanged Dark sources into suite directories.
REVIEWED_SUITE_DIRECTORIES_DIFF = "83b5026f4dba0f820326d8c7113bcad89c3cbad4b030531a63c0221b923949cd"
# The reviewed addition of 11 diagnostic programs across all four suites.
REVIEWED_DIAGNOSTIC_ADDITIONS_DIFF = "4916ce3e946eb831593cd27c4eda846eea61210ae8b4c2ac1b30a6d61d00174d"
# Only the initial addition of the diagnostic static site generator.
STATIC_SITE_ADDITION_DIFF = "97044a74f2f3524fbbd34f280349604390463c7b9ffb7c714da06c49f38c738d"
# The reviewed alignment of FASTA, Huffman, LRU, and Matmul with their reference work.
REVIEWED_WORKLOAD_ALIGNMENT_DIFF = "3e2358d0e3180b524c56b85cd1d11d9dd2a88bd162efeb0c35472e22e96f9eb7"
# Three reviewed applications together with their corpus and input generator.
REVIEWED_APPLICATION_ADDITIONS_DIFF = "a817b5e159c4f08c0791a24437ae902ac1c3398414495fe9f8fdb18934bbd3ad"
# Source statistics, Python linting, JavaScript minification and SVG rendering.
REVIEWED_SOURCE_AND_SVG_ADDITIONS_DIFF = "b7aa25128ed511d2d828ca86ef4818bc88b39d7cc592683bf60ee6f17861c73a"
# The same four additions against a base that predates the three applications in #347.
REVIEWED_SEVEN_APPLICATIONS_DIFF = "cae720a7a21e378556d2135d88162af2293ee1650686bb1d1d106a16beb83995"
# The reviewed nsieve switch to public Boolean list operations and single-pass counting.
REVIEWED_NSIEVE_FLAGS_DIFF = "c659d8988686b4887f7a209f1d017fbbc93b92db05a9fcdf515cbb231b0bad7c"
DARK_WORKLOAD_PATHSPEC = ":(glob)benchmarks/problems/**/dark/**"


class SourceGateError(ValueError):
    """The requested Git comparison could not establish source integrity."""


def git(repo: Path, *args: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        ("git", "-C", str(repo), *args),
        check=False,
        capture_output=True,
    )


def is_argument_index_migration(repo: Path, base: str, path: str) -> bool:
    """Recognize only the positional argument-index migration."""
    if Path(path).name != "main.dark":
        return False
    before = git(repo, "show", f"{base}:{path}")
    after = git(repo, "show", f"HEAD:{path}")
    if before.returncode or after.returncode:
        return False
    expected = before.stdout.replace(
        b"let benchmarkArg (index: Int) : Int64 =",
        b"let benchmarkArg (index: Int64) : Int64 =",
    )
    expected = re.sub(
        rb"(\b(?:benchmarkArg|Stdlib\.Cli\.__Args\.(?:get|int64))[ \t]+[0-9]+)z\b",
        rb"\1L",
        expected,
    )
    return expected != before.stdout and after.stdout == expected


def changed_benchmark_sources(repo: Path, base: str) -> tuple[str, ...]:
    ancestor = git(repo, "merge-base", "--is-ancestor", base, "HEAD")
    if ancestor.returncode != 0:
        detail = ancestor.stderr.decode(errors="replace").strip()
        raise SourceGateError(
            f"benchmark source base is not an ancestor of HEAD: {base}"
            + (f" ({detail})" if detail else "")
        )

    comparison = git(
        repo,
        "diff",
        "--raw",
        "--no-abbrev",
        "--no-renames",
        "-z",
        f"{base}..HEAD",
        "--",
        DARK_WORKLOAD_PATHSPEC,
        ":(glob)benchmarks/problems/*/*/input.txt",
        "benchmarks/infrastructure/application_inputs.py",
    )
    if comparison.returncode != 0:
        detail = comparison.stderr.decode(errors="replace").strip()
        raise SourceGateError(
            "could not compare benchmark problem sources"
            + (f": {detail}" if detail else "")
        )
    if hashlib.sha256(comparison.stdout).hexdigest() in (
        REVIEWED_CALL_SYNTAX_DIFF, REVIEWED_INTEGER_SUFFIX_DIFF,
        REVIEWED_CONSTRUCTOR_PATTERN_DIFF, REVIEWED_INTEGER_DICT_KEY_DIFF,
        REVIEWED_COLLECTION_NAMES_DIFF,
        REVIEWED_SHARED_STDLIB_NAMES_DIFF,
        REVIEWED_SHARED_STDLIB_TRAITS_DIFF, REVIEWED_REBASED_STDLIB_TRAITS_DIFF,
        REVIEWED_LIST_SET_AT_DIFF, REVIEWED_LIST_SWAPS_AND_FOLDS_DIFF,
        REVIEWED_FANNKUCH_PREFIX_RESTORE_DIFF, REVIEWED_SUITE_DIRECTORIES_DIFF,
        REVIEWED_DIAGNOSTIC_ADDITIONS_DIFF,
        STATIC_SITE_ADDITION_DIFF,
        REVIEWED_WORKLOAD_ALIGNMENT_DIFF,
        REVIEWED_APPLICATION_ADDITIONS_DIFF,
        REVIEWED_SOURCE_AND_SVG_ADDITIONS_DIFF,
        REVIEWED_SEVEN_APPLICATIONS_DIFF,
        REVIEWED_NSIEVE_FLAGS_DIFF,
    ):
        return ()
    # With rename detection disabled, raw diff records alternate metadata and path.
    paths = (path.decode(errors="surrogateescape")
             for path in comparison.stdout.split(b"\0")[1::2])
    return tuple(sorted(
        path for path in paths if not is_argument_index_migration(repo, base, path)
    ))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="integration base revision")
    parser.add_argument(
        "--repo",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="repository root (default: inferred from this script)",
    )
    args = parser.parse_args()

    try:
        changed = changed_benchmark_sources(args.repo.resolve(), args.base)
    except (OSError, SourceGateError) as error:
        print(f"Benchmark source integrity gate failed: {error}")
        return 1

    if not changed:
        print("Benchmark source integrity gate passed")
        return 0

    print(
        "Benchmark source integrity gate failed: "
        "candidate changes Darklang benchmark problem sources"
    )
    for path in changed[:20]:
        print(f"  - {path}")
    if len(changed) > 20:
        print(f"  - ... and {len(changed) - 20} more")
    print(
        "Remove Darklang benchmark problem source changes from the task branch before integration."
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
