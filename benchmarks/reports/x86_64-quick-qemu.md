# x86_64-quick-qemu comparison

Architecture: `x86_64`. Profile: `quick`.

Measurement policy: `qemu-tcg-plugin-guest-insns-v1:qemu-11.2.0:rustc-1.100.1`.

Current workload contract: `f964978c3f2727738d08eb354c707228e98f8c924b0b457a2bdd7cb864a12f88`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Each geometric mean requires a current, audited Darklang/Rust pair for every workload.

| Suite                  | Workloads | Audited Rust pairs | Darklang / Rust | Programs                                                                                                                                                                                                                                                                                                                                              |
| ---------------------- | --------: | -----------------: | --------------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |         1 |                  1 |        147.513x | `tinytemplate`                                                                                                                                                                                                                                                                                                                                        |
| Application components |         6 |                  6 |          2.669x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`                                                                                                                                                                                                                                                                                   |
| Benchmark games        |        13 |                 13 |          0.776x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`                                                                                                                                                                                            |
| Microbenchmarks        |         9 |                  9 |          0.549x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                                                                                                                                                                                                                  |
| All workloads          |        29 |                 29 |          1.078x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden` |

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                         | Current rows | Audited current rows | Build flags  | Runtime flags |
| -------------------- | ---------------------------------------- | -------------------------------- | ------------ | -------------------- | ------------ | ------------- |
| Darklang             | b08718d7c3b85b9d3ad7ee6ccff0a5d6c972ff62 | 2026-12-26T18:56:52.808746+00:00 | 29/29        | 29/29                | not recorded | not recorded  |
| Rust                 | b08718d7c3b85b9d3ad7ee6ccff0a5d6c972ff62 | 2026-12-26T18:56:52.808746+00:00 | 29/29        | 29/29                | not recorded | not recorded  |
| Haskell              | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |
| Python               | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |
| Node                 | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |
| Roc                  | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |
| OCaml 5              | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |
| Koka                 | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |
| Darklang interpreter | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded | not recorded  |

Audited means the measured workload and implementation sources have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |   Darklang |       Rust |      Haskell |       Python |         Node |          Roc |      OCaml 5 |         Koka | Darklang interpreter |
| --------------- | ---------: | ---------: | -----------: | -----------: | -----------: | -----------: | -----------: | -----------: | -------------------: |
| ackermann       |  2,840,993 |  1,700,337 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| binary_trees    |    938,795 |  4,502,028 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| collatz         |    760,257 |    841,371 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| edigits         |  2,382,373 |    322,725 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| factorial       |      5,426 |    302,378 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fannkuch        |    333,507 |    298,407 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fasta           |    429,139 |    327,089 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fft             |  2,659,039 |    492,474 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fib             |    341,628 |    507,813 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| huffman         |  3,469,567 |    384,223 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| leibniz         |  2,152,887 |  1,093,560 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| mandelbrot      |  1,359,284 |  1,257,492 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| matmul          |     57,253 |    299,702 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| merkletrees     |    592,903 |    653,022 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| myers_diff      |  1,442,273 |    521,130 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nbody           |    118,419 |    351,126 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nqueen          |    529,475 |    694,549 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nsieve          |    441,933 |    296,479 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| pisum           |    155,022 |    340,368 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| primes          |    156,041 |    393,526 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| quicksort       |    247,581 |    314,642 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| raytracer       |  1,818,837 |    489,933 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| regex_lite      |    308,905 |    346,039 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| spectral_norm   |    225,024 |    305,688 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| string_equality |    752,228 |    678,599 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| sum_to_n        |     54,542 |    294,170 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tak             | 56,730,993 | 42,400,277 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tinytemplate    | 98,636,375 |    668,663 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| warden          |    244,921 |    303,070 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.671x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    |   0.209x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         |   0.904x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         |   7.382x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       |   0.018x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        |   1.118x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           |   1.312x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             |   5.399x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             |   0.673x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         |   9.030x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         |   1.969x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      |   1.081x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          |   0.191x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     |   0.908x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      |   2.768x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           |   0.337x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          |   0.762x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          |   1.491x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           |   0.455x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          |   0.397x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       |   0.787x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       |   3.712x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      |   0.893x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   |   0.736x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality |   1.109x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        |   0.185x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             |   1.338x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    | 147.513x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          |   0.808x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |            147.513x |         98,636,375 |          1/1 | audited    |
| Rust                 |              1.000x |            668,663 |          1/1 | audited    |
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
| Darklang             |              2.669x |          9,943,542 |          6/6 | audited    |
| Rust                 |              1.000x |          2,536,869 |          6/6 | audited    |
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
| Darklang             |              0.776x |          7,811,727 |        13/13 | audited    |
| Rust                 |              1.000x |         10,016,475 |        13/13 | audited    |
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
| Darklang             |              0.549x |         63,793,976 |          9/9 | audited    |
| Rust                 |              1.000x |         48,158,873 |          9/9 | audited    |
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
| Darklang             |              1.078x |        180,185,620 |        29/29 | audited    |
| Rust                 |              1.000x |         61,380,880 |        29/29 | audited    |
| Haskell              |         unavailable |        unavailable |         0/29 | incomplete |
| Python               |         unavailable |        unavailable |         0/29 | incomplete |
| Node                 |         unavailable |        unavailable |         0/29 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/29 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/29 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/29 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/29 | incomplete |
