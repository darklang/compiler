# x86_64-full-cachegrind comparison

Architecture: `x86_64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `4635e1340878d76e8625ddea643585651f10892e3c57fcb7c05ce159852ac545`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Each geometric mean requires a current, audited Darklang/Rust pair for every workload.

| Suite                  | Workloads | Audited Rust pairs | Darklang / Rust | Programs                                                                                                                                                                                                                                                                                                                                              |
| ---------------------- | --------: | -----------------: | --------------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |         1 |                  1 |        110.198x | `tinytemplate`                                                                                                                                                                                                                                                                                                                                        |
| Application components |         6 |                  6 |          4.755x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`                                                                                                                                                                                                                                                                                   |
| Benchmark games        |        13 |                 13 |          6.447x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`                                                                                                                                                                                            |
| Microbenchmarks        |         9 |                  9 |          0.560x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                                                                                                                                                                                                                  |
| All workloads          |        29 |                 29 |          3.127x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden` |

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags |
| -------------------- | ---------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------- |
| Darklang             | acf853eb3526dbc8a49e919821e2f861e2749c8a | 2026-12-29T00:32:16+00:00        | 29/29        | 29/29                | not recorded                                             | not recorded  |
| Rust                 | rustc 1.98.0 (88d9e12ae 2026-08-18)      | 2026-11-29T23:12:18.135765+00:00 | 29/29        | 29/29                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded  |
| Haskell              | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Python               | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Node                 | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Roc                  | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| OCaml 5              | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Koka                 | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Darklang interpreter | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |

Audited means the measured workload and implementation sources have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |    Darklang |        Rust |      Haskell |       Python |         Node |          Roc |      OCaml 5 |         Koka | Darklang interpreter |
| --------------- | ----------: | ----------: | -----------: | -----------: | -----------: | -----------: | -----------: | -----------: | -------------------: |
| ackermann       | 184,176,703 |  95,179,097 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| binary_trees    |  12,029,322 |  56,123,366 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| collatz         |  99,027,874 |  98,579,776 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| edigits         |  29,737,724 |     841,247 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| factorial       |      54,511 |   1,076,494 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fannkuch        | 147,925,794 |   1,675,413 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fasta           |   6,442,436 |     924,309 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fft             |   2,364,862 |     486,144 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fib             |   9,854,220 |   6,529,946 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| huffman         | 100,641,263 |   2,720,399 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| leibniz         |  25,002,671 |  15,295,280 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| mandelbrot      |  21,673,403 |  15,715,553 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| matmul          |  41,386,772 |     690,250 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| merkletrees     |   3,771,935 |   2,590,105 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| myers_diff      |   3,037,329 |     786,680 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nbody           |  11,123,420 |   5,708,053 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nqueen          |  10,712,821 |   8,322,853 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nsieve          |  40,139,667 |     421,622 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| pisum           |   1,104,534 |   1,546,601 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| primes          |   2,377,542 |   2,339,308 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| quicksort       |  59,857,582 |   6,162,665 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| raytracer       |  41,095,029 |   5,797,432 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| regex_lite      |     649,343 |     435,839 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| spectral_norm   | 175,802,968 |   6,993,656 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| string_equality |   1,487,688 |   1,180,215 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| sum_to_n        |      54,502 |     296,562 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tak             |  56,730,000 | 421,359,546 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tinytemplate    |  51,675,951 |     468,939 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| warden          |     491,078 |     311,657 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.935x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    |   0.214x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         |   1.005x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         |  35.350x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       |   0.051x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        |  88.292x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           |   6.970x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             |   4.865x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             |   1.509x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         |  36.995x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         |   1.635x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      |   1.379x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          |  59.959x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     |   1.456x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      |   3.861x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           |   1.949x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          |   1.287x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          |  95.203x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           |   0.714x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          |   1.016x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       |   9.713x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       |   7.088x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      |   1.490x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   |  25.137x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality |   1.261x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        |   0.184x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             |   0.135x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    | 110.198x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          |   1.576x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |            110.198x |         51,675,951 |          1/1 | audited    |
| Rust                 |              1.000x |            468,939 |          1/1 | audited    |
| Haskell              |         unavailable |        unavailable |          0/1 | incomplete |
| Python               |         unavailable |        unavailable |          0/1 | incomplete |
| Node                 |         unavailable |        unavailable |          0/1 | incomplete |
| Roc                  |         unavailable |        unavailable |          0/1 | incomplete |
| OCaml 5              |         unavailable |        unavailable |          0/1 | incomplete |
| Koka                 |         unavailable |        unavailable |          0/1 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |          0/1 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              4.755x |        148,278,904 |          6/6 | audited    |
| Rust                 |              1.000x |         10,538,151 |          6/6 | audited    |
| Haskell              |         unavailable |        unavailable |          0/6 | incomplete |
| Python               |         unavailable |        unavailable |          0/6 | incomplete |
| Node                 |         unavailable |        unavailable |          0/6 | incomplete |
| Roc                  |         unavailable |        unavailable |          0/6 | incomplete |
| OCaml 5              |         unavailable |        unavailable |          0/6 | incomplete |
| Koka                 |         unavailable |        unavailable |          0/6 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |          0/6 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              6.447x |        562,981,386 |        13/13 | audited    |
| Rust                 |              1.000x |        108,508,400 |        13/13 | audited    |
| Haskell              |         unavailable |        unavailable |         0/13 | incomplete |
| Python               |         unavailable |        unavailable |         0/13 | incomplete |
| Node                 |         unavailable |        unavailable |         0/13 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/13 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/13 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/13 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/13 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              0.560x |        377,492,703 |          9/9 | audited    |
| Rust                 |              1.000x |        641,043,517 |          9/9 | audited    |
| Haskell              |         unavailable |        unavailable |          0/9 | incomplete |
| Python               |         unavailable |        unavailable |          0/9 | incomplete |
| Node                 |         unavailable |        unavailable |          0/9 | incomplete |
| Roc                  |         unavailable |        unavailable |          0/9 | incomplete |
| OCaml 5              |         unavailable |        unavailable |          0/9 | incomplete |
| Koka                 |         unavailable |        unavailable |          0/9 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |          0/9 | incomplete |

### All 29 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              3.127x |      1,140,428,944 |        29/29 | audited    |
| Rust                 |              1.000x |        760,559,007 |        29/29 | audited    |
| Haskell              |         unavailable |        unavailable |         0/29 | incomplete |
| Python               |         unavailable |        unavailable |         0/29 | incomplete |
| Node                 |         unavailable |        unavailable |         0/29 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/29 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/29 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/29 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/29 | incomplete |
