# x86_64-full-cachegrind comparison

Architecture: `x86_64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `4635e1340878d76e8625ddea643585651f10892e3c57fcb7c05ce159852ac545`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags |
| -------------------- | ---------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------- |
| Darklang             | d8813cae80c800cf4443137703038a5ab36bcd63 | 2026-11-29T23:10:45+00:00        | 29/29        | 29/29                | not recorded                                             | not recorded  |
| Rust                 | rustc 1.98.0 (88d9e12ae 2026-08-18)      | 2026-11-29T23:12:18.135765+00:00 | 29/29        | 29/29                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded  |
| Haskell              | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Python               | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Node                 | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Roc                  | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| OCaml 5              | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Koka                 | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |
| Darklang interpreter | not recorded                             | not recorded                     | 0/29         | 0/0                  | not recorded                                             | not recorded  |

Audited means the implementation's algorithm and source have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |    Darklang |        Rust |      Haskell |       Python |         Node |          Roc |      OCaml 5 |         Koka | Darklang interpreter |
| --------------- | ----------: | ----------: | -----------: | -----------: | -----------: | -----------: | -----------: | -----------: | -------------------: |
| ackermann       | 184,177,947 |  95,179,097 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| binary_trees    |  12,916,489 |  56,123,366 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| collatz         | 185,400,967 |  98,579,776 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| edigits         |  57,002,284 |     841,247 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| factorial       |      63,641 |   1,076,494 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fannkuch        | 208,101,950 |   1,675,413 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fasta           |  10,393,063 |     924,309 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fft             |   2,942,675 |     486,144 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fib             |   9,856,214 |   6,529,946 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| huffman         | 175,010,546 |   2,720,399 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| leibniz         |  43,009,816 |  15,295,280 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| mandelbrot      |  21,677,332 |  15,715,553 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| matmul          |  75,289,870 |     690,250 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| merkletrees     |   3,775,077 |   2,590,105 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| myers_diff      | 257,586,096 |     786,680 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nbody           |  11,878,819 |   5,708,053 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nqueen          |  10,714,414 |   8,322,853 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nsieve          | 510,025,768 |     421,622 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| pisum           |   1,512,311 |   1,546,601 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| primes          |   5,741,668 |   2,339,308 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| quicksort       | 219,082,418 |   6,162,665 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| raytracer       |  71,950,303 |   5,797,432 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| regex_lite      |   1,632,679 |     435,839 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| spectral_norm   | 259,495,879 |   6,993,656 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| string_equality |   1,496,200 |   1,180,215 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| sum_to_n        |      61,493 |     296,562 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tak             |  56,734,357 | 421,359,546 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tinytemplate    |  97,874,405 |     468,939 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| warden          |   1,000,347 |     311,657 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       |  Darklang |   Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | --------: | -----: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       |    1.935x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    |    0.230x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         |    1.881x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         |   67.759x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       |    0.059x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        |  124.209x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           |   11.244x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             |    6.053x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             |    1.509x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         |   64.333x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         |    2.812x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      |    1.379x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          |  109.076x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     |    1.457x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      |  327.434x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           |    2.081x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          |    1.287x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          | 1209.675x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           |    0.978x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          |    2.454x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       |   35.550x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       |   12.411x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      |    3.746x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   |   37.104x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality |    1.268x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        |    0.207x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             |    0.135x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    |  208.715x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          |    3.210x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Original 21 workloads

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fib`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `spectral_norm`, `sum_to_n`, `tak`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              3.767x |      1,886,911,777 |        21/21 | audited    |
| Rust                 |              1.000x |        748,371,702 |        21/21 | audited    |
| Haskell              |         unavailable |        unavailable |         0/21 | incomplete |
| Python               |         unavailable |        unavailable |         0/21 | incomplete |
| Node                 |         unavailable |        unavailable |         0/21 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/21 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/21 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/21 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/21 | incomplete |

### All 29 workloads

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              5.645x |      2,496,405,028 |        29/29 | audited    |
| Rust                 |              1.000x |        760,559,007 |        29/29 | audited    |
| Haskell              |         unavailable |        unavailable |         0/29 | incomplete |
| Python               |         unavailable |        unavailable |         0/29 | incomplete |
| Node                 |         unavailable |        unavailable |         0/29 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/29 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/29 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/29 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/29 | incomplete |
