# arm64-quick-cachegrind comparison

Architecture: `arm64`. Profile: `quick`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `f91c0735b4569dda5c5fb3c0f4a266286e6219797656f731a122ee81dd21e060`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Every workload counts toward Dark regressions. Only audited pairs enter the Rust geometric mean.

| Suite                  | Workloads | Rust pairs | Darklang / Rust | Included programs                                                                                                                                                   |
| ---------------------- | --------: | ---------: | --------------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |         4 |          1 |     unavailable | `tinytemplate`                                                                                                                                                      |
| Application components |        10 |         10 |     unavailable | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                  |
| Benchmark games        |        14 |         14 |     unavailable | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv` |
| Microbenchmarks        |        12 |          9 |     unavailable | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                                |

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                  | Current rows | Audited current rows | Build flags  | Runtime flags |
| -------------------- | ---------------------------------------- | ------------------------- | ------------ | -------------------- | ------------ | ------------- |
| Darklang             | de6c55ef4741db9aa42e3570e59217dc6e73bd19 | 2027-01-01T12:32:08+00:00 | 40/40        | 34/40                | not recorded | not recorded  |
| Rust                 | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| Haskell              | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| Python               | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| Node                 | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| Roc                  | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| OCaml 5              | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| Koka                 | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |
| Darklang interpreter | not recorded                             | not recorded              | 0/40         | 0/0                  | not recorded | not recorded  |

Audited means the implementation's algorithm and source have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |   Darklang |         Rust |                Haskell |       Python |                   Node |          Roc |                OCaml 5 |                   Koka | Darklang interpreter |
| --------------- | ---------: | -----------: | ---------------------: | -----------: | ---------------------: | -----------: | ---------------------: | ---------------------: | -------------------: |
| ackermann       |  1,894,081 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| binary_trees    |    794,943 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| collatz         |    300,349 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| edigits         |    619,460 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| factorial       |      3,260 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fannkuch        |    125,837 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fasta           |    245,469 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fft             |    660,175 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fib             |    264,258 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| huffman         |    886,241 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| leibniz         |    851,947 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| mandelbrot      |    949,806 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| matmul          |     17,869 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| merkletrees     |    606,659 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| myers_diff      |    452,407 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nbody           |    106,522 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nqueen          |    342,403 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nsieve          |     96,389 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| pisum           |     83,383 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| primes          |     57,463 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| quicksort       |    108,254 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| raytracer       |    580,013 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| regex_lite      |    121,191 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| spectral_norm   |     59,358 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| string_equality |    589,988 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| sum_to_n        |     52,947 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tak             | 48,001,541 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tinytemplate    | 56,189,781 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| warden          |    109,260 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| astar           |    114,636 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_decode   |     34,051 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_encode   |     26,747 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| constant_fold   |    204,731 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| deriv           |    100,059 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| dissimilar      |    806,184 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| jql             |    102,750 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| json_decode     |  1,806,968 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| lru             |  4,902,783 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| pulldown_cmark  |    309,575 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| words_trie      |    524,678 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       |    Darklang |        Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| astar           | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| base64_decode   | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| base64_encode   | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| constant_fold   | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| deriv           | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| dissimilar      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| jql             | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| json_decode     | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| lru             | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pulldown_cmark  | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| words_trie      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |          4/4 | incomplete |
| Rust                 |         unavailable |        unavailable |          0/4 | incomplete |
| Haskell              |         unavailable |        unavailable |          0/4 | incomplete |
| Python               |         unavailable |        unavailable |          0/4 | incomplete |
| Node                 |         unavailable |        unavailable |          0/4 | incomplete |
| Roc                  |         unavailable |        unavailable |          0/4 | incomplete |
| OCaml 5              |         unavailable |        unavailable |          0/4 | incomplete |
| Koka                 |         unavailable |        unavailable |          0/4 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |          0/4 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |        10/10 | incomplete |
| Rust                 |         unavailable |        unavailable |         0/10 | incomplete |
| Haskell              |         unavailable |        unavailable |         0/10 | incomplete |
| Python               |         unavailable |        unavailable |         0/10 | incomplete |
| Node                 |         unavailable |        unavailable |         0/10 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/10 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/10 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/10 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/10 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |        14/14 | incomplete |
| Rust                 |         unavailable |        unavailable |         0/14 | incomplete |
| Haskell              |         unavailable |        unavailable |         0/14 | incomplete |
| Python               |         unavailable |        unavailable |         0/14 | incomplete |
| Node                 |         unavailable |        unavailable |         0/14 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/14 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/14 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/14 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/14 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |        12/12 | incomplete |
| Rust                 |         unavailable |        unavailable |         0/12 | incomplete |
| Haskell              |         unavailable |        unavailable |         0/12 | incomplete |
| Python               |         unavailable |        unavailable |         0/12 | incomplete |
| Node                 |         unavailable |        unavailable |         0/12 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/12 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/12 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/12 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/12 | incomplete |

### All 40 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |        40/40 | incomplete |
| Rust                 |         unavailable |        unavailable |         0/40 | incomplete |
| Haskell              |         unavailable |        unavailable |         0/40 | incomplete |
| Python               |         unavailable |        unavailable |         0/40 | incomplete |
| Node                 |         unavailable |        unavailable |         0/40 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/40 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/40 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/40 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/40 | incomplete |
