#!/usr/bin/env bash
# check-deep-recursion.sh - Run the deep recursion and stack fault fixtures on this host.
# CI runs them on Linux only; run this on a Mac to check macOS.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
echo "checking deep recursion on $(uname -sm)"
./build --quiet
# countDown and List.map a million deep, "Out of stack" with exit 1, and a null read still crashing.
./run-tests --filter=deep-recursion
./run-tests --filter=bad-pointer-fault
