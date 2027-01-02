#!/bin/bash
# build_dark_batch.sh - Compile benchmark programs with one reusable stdlib build.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCHMARKS_DIR="$(dirname "$SCRIPT_DIR")"
PROJECT_ROOT="$(dirname "$BENCHMARKS_DIR")"
COMPILER="$PROJECT_ROOT/dark"
OUTPUT_DIR=""
PROBLEMS_DIR="$BENCHMARKS_DIR/problems"
EXTRA_SOURCES=""
TARGET_ARGS=()
KEEP_GOING=false
BENCHMARKS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --compiler=*) COMPILER="${1#*=}" ;;
        --output-dir=*) OUTPUT_DIR="${1#*=}" ;;
        --problems-dir=*) PROBLEMS_DIR="${1#*=}" ;;
        --extra-sources=*) EXTRA_SOURCES="${1#*=}" ;;
        --target=*) TARGET_ARGS=("$1") ;;
        --keep-going) KEEP_GOING=true ;;
        --*)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
        *) BENCHMARKS+=("$1") ;;
    esac
    shift
done

if [[ -z "$OUTPUT_DIR" || ( ${#BENCHMARKS[@]} -eq 0 && -z "$EXTRA_SOURCES" ) ]]; then
    echo "Usage: $0 [--compiler=PATH] [--target=TARGET] [--keep-going] [--problems-dir=PATH] [--extra-sources=DIR] --output-dir=PATH BENCHMARK..." >&2
    exit 1
fi

if [[ ! -x "$COMPILER" ]]; then
    echo "Dark compiler is not executable: $COMPILER" >&2
    exit 1
fi

# Trusted benchmark inputs use the private positional-argument helper.
BATCH_ARGS=(--batch --quiet --allow-internal "${TARGET_ARGS[@]}")
if "$KEEP_GOING"; then
    BATCH_ARGS+=(--keep-going)
fi
if [[ -n "$EXTRA_SOURCES" ]]; then
    BATCH_ARGS+=(--report "$OUTPUT_DIR/batch.jsonl")
fi
BATCH_ARGS+=(--)
OUTPUTS=()
for benchmark in "${BENCHMARKS[@]}"; do
    sources=("$PROBLEMS_DIR"/*/"$benchmark/dark/main.dark")
    if [[ ${#sources[@]} -ne 1 ]]; then
        echo "Ambiguous Dark benchmark: $benchmark" >&2
        exit 1
    fi
    source_path="${sources[0]}"
    output_path="$OUTPUT_DIR/$benchmark/dark/main"
    if [[ ! -f "$source_path" ]]; then
        echo "Dark benchmark source not found: $source_path" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$output_path")"
    rm -f "$output_path"
    BATCH_ARGS+=("$source_path" "$output_path")
    OUTPUTS+=("$output_path")
done

# Append diagnostics after the canonical inputs to share library preparation
# without changing the order or the paths of any scored program.
if [[ -n "$EXTRA_SOURCES" ]]; then
    mkdir -p "$OUTPUT_DIR/robustness"
    for source_path in "$EXTRA_SOURCES"/*.dark; do
        if [[ ! -f "$source_path" ]]; then
            echo "No Dark sources in $EXTRA_SOURCES" >&2
            exit 1
        fi
        filename=${source_path##*/}
        output_path="$OUTPUT_DIR/robustness/${filename%.dark}"
        rm -f "$output_path"
        BATCH_ARGS+=("$source_path" "$output_path")
        OUTPUTS+=("$output_path")
    done
fi

status=0
"$COMPILER" "${BATCH_ARGS[@]}" || status=$?
if [[ "$status" -ne 0 ]] && ! "$KEEP_GOING"; then
    for output_path in "${OUTPUTS[@]}"; do
        rm -f "$output_path"
    done
    exit "$status"
fi

for output_path in "${OUTPUTS[@]}"; do
    if "$KEEP_GOING" && [[ ! -f "$output_path" ]]; then
        continue
    fi
    chmod +x "$output_path"
done
exit "$status"
