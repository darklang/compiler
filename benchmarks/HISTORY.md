# Full-profile benchmark history

## November 30, 2026 checkpoint

Both native full Cachegrind snapshots are preserved in commit `58910b421`. Each
run covered all 29 workloads. The ratio is the geometric mean of Darklang
instructions divided by the recorded, audited Rust instructions.

| Track | Dark compiler | Measurement time (UTC) | Dark instructions | Dark / Rust | Saved data |
| --- | --- | --- | ---: | ---: | --- |
| ARM64 full Cachegrind | `4ab9c3abc` | Nov 29, 23:21 | 1,446,189,299 | 4.264× | [Snapshot](https://github.com/darklang/compiler/blob/58910b421c201fb42d05d2a3036fdf074ba38b40/benchmarks/baselines/dark-arm64-full-cachegrind.json) · [Report](https://github.com/darklang/compiler/blob/58910b421c201fb42d05d2a3036fdf074ba38b40/benchmarks/reports/arm64-full-cachegrind.md) |
| x86-64 full Cachegrind | `6c387d1a5` | Nov 30, 09:05 | 2,192,846,368 | 4.649× | [Snapshot](https://github.com/darklang/compiler/blob/58910b421c201fb42d05d2a3036fdf074ba38b40/benchmarks/baselines/dark-x86_64-full-cachegrind.json) · [Report](https://github.com/darklang/compiler/blob/58910b421c201fb42d05d2a3036fdf074ba38b40/benchmarks/reports/x86_64-full-cachegrind.md) |

## December 26, 2026 ARM64 reset

The full native ARM64 Cachegrind run at `127962113` passed all 29 workload
smoke checks and measured 1,057,478,597 instructions. Its geometric instruction
ratio against the November checkpoint was `0.726548×`, a reduction of 27.35%.
Twenty-five workloads used fewer instructions. The reset adopts the measured
counts below for the four workloads whose counts increased.

| Workload | November instructions | December instructions | Change |
| --- | ---: | ---: | ---: |
| `collatz` | 70,193,190 | 91,656,924 | +30.578% |
| `fannkuch` | 154,756,443 | 166,541,177 | +7.615% |
| `fft` | 1,806,774 | 1,812,656 | +0.326% |
| `spectral_norm` | 173,132,287 | 184,365,153 | +6.488% |

## January 1, 2027 ARM64 input reset

The [input policy](README.md#cachegrind-mode-default) changed at `55b5d6f86`.
At `87ff85423`, serial and parallel workers also began using the same initial
signal dispositions. The full and quick snapshots start new comparisons at
that revision. All 47 regression programs remain in each profile.

| Profile | Previous inputs | New inputs | Programs doing less work |
| --- | ---: | ---: | ---: |
| Full | 1,289,988,843 | 162,781,961 | 42 |
| Quick | 140,920,889 | 59,964,868 | 16 |

Both columns count Dark instructions using the same executable for each
program. For example, the full LRU stream fell from 10,000 requests to 300
and still produced 19 hits, 281 misses and 257 evictions. The counts measure
a change in workload size. On identical inputs the parent and candidate
compilers produced byte-identical programs in all 47 cases.
