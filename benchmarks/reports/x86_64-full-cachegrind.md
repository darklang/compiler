# x86_64-full-cachegrind comparison

Architecture: `x86_64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `4635e1340878d76e8625ddea643585651f10892e3c57fcb7c05ce159852ac545`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags |
| -------------------- | ---------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------- |
| Darklang             | 241030a90ba0eaec1d55a5104444ec67051f3de0 | 2026-12-28T21:25:47+00:00        | 29/29        | 29/29                | not recorded                                             | not recorded  |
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
| ackermann       | 184,176,703 |  95,179,097 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| binary_trees    |  12,029,322 |  56,123,366 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| collatz         | 134,972,614 |  98,579,776 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| edigits         |  29,926,124 |     841,247 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| factorial       |      54,511 |   1,076,494 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fannkuch        | 147,925,794 |   1,675,413 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fasta           |   6,769,110 |     924,309 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fft             |   2,490,034 |     486,144 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| fib             |   9,854,220 |   6,529,946 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| huffman         | 102,056,632 |   2,720,399 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| leibniz         |  43,002,671 |  15,295,280 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| mandelbrot      |  21,673,403 |  15,715,553 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| matmul          |  44,574,644 |     690,250 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| merkletrees     |   3,771,950 |   2,590,105 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| myers_diff      |   3,158,373 |     786,680 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nbody           |  11,473,577 |   5,708,053 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nqueen          |  10,712,821 |   8,322,853 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| nsieve          |  44,935,809 |     421,622 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| pisum           |   1,504,534 |   1,546,601 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| primes          |   3,022,722 |   2,339,308 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| quicksort       |  59,977,581 |   6,162,665 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| raytracer       |  43,498,375 |   5,797,432 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| regex_lite      |     649,444 |     435,839 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| spectral_norm   | 175,802,972 |   6,993,656 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| string_equality |   1,487,688 |   1,180,215 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| sum_to_n        |      54,502 |     296,562 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tak             |  56,730,000 | 421,359,546 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| tinytemplate    |  51,684,263 |     468,939 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |
| warden          |     515,031 |     311,657 | not measured | not measured | not measured | not measured | not measured | not measured |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.935x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    |   0.214x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         |   1.369x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         |  35.574x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       |   0.051x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        |  88.292x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           |   7.323x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             |   5.122x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             |   1.509x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         |  37.515x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         |   2.811x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      |   1.379x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          |  64.578x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     |   1.456x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      |   4.015x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           |   2.010x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          |   1.287x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          | 106.578x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           |   0.973x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          |   1.292x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       |   9.732x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       |   7.503x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      |   1.490x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   |  25.137x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality |   1.261x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        |   0.184x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             |   0.135x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    | 110.215x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          |   1.653x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Original 21 workloads

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fib`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `spectral_norm`, `sum_to_n`, `tak`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.648x |      1,002,945,584 |        21/21 | audited    |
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
| Darklang             |              3.338x |      1,208,485,424 |        29/29 | audited    |
| Rust                 |              1.000x |        760,559,007 |        29/29 | audited    |
| Haskell              |         unavailable |        unavailable |         0/29 | incomplete |
| Python               |         unavailable |        unavailable |         0/29 | incomplete |
| Node                 |         unavailable |        unavailable |         0/29 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/29 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/29 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/29 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/29 | incomplete |
