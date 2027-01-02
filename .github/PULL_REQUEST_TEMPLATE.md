## Problem

<!-- Explain what motivated the PR and why it matters. For a bug, describe what happened and what should have happened. Include a small example when it helps. -->

## Solution

<!-- Summarize the approach and explain how it solves the problem. Describe the resulting behavior where it changes. -->

## Implementation details

<!-- Explain the implementation choices, tradeoffs, and edge cases that matter for review. -->

## Committed

<!-- List the reviewed commit SHA and subject, or the relevant commits for a series. -->

## Verification

<!-- Give exact commands and results. Use ✅ passed, ⏳ pending, ⏭️ skipped with a reason, or ❌ failed. Remove lines that do not apply. -->

- Tests —
- Other validation —
- CI —

## Benchmarks

<!-- Run ./benchmarks/run_benchmarks.sh --verify-parent --parent "$(git merge-base HEAD origin/main)" full. Include the target, base SHA, and current/parent instruction ratio. List any workloads that used more instructions, including those below 0.1%, and explain the cause when known. Link benchmark-comparison.md from the CircleCI test job's Artifacts tab when available. -->

- Local command and result —
- Before (parent) multiplier vs Rust —
- After (PR) multiplier vs Rust —
- Workload changes —
- CircleCI comparison —

<!--
Report both multipliers as Darklang divided by Rust, for example 5.2x before
and 4.8x after. Use the same target, profile, workload set, metric, and Rust
reference for both. For suite-wide results, use the geometric mean of the
per-workload ratios. Label elapsed-time multipliers as runtime and Cachegrind
multipliers as instructions. Use "unavailable" if matching Rust data is incomplete.
-->

## Optimization coverage

<!-- For compiler optimizations, include the motivating workload, independent
example, robustness group and variant counts on both compilers. Explain missed
variants or a lack of improvement. Link the optimization-robustness.md artifact.
If reusing coverage, include a Robustness: <group> trailer in a commit.
For changes outside generated-code optimization, state the reason from your
Robustness-Exempt: <reason> commit trailer. Omit this section if unrelated. -->

- Group and independent example —
- Parent and candidate counts by variant —
- Limitations or exemption for review —

## Notes

<!-- List remaining risks, caveats, or work. Remove this section if empty. -->
