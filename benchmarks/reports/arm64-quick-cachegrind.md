# arm64-quick-cachegrind comparison

Architecture: `arm64`. Profile: `quick`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `f83eb41389ea2dbe7bca46c3e7bcd9b55cd9ab44857f43578d8e74c57a0c0fe5`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Every workload counts toward Dark regressions. Only audited pairs enter the Rust geometric mean.

| Suite                  | Workloads | Rust pairs | Darklang / Rust | Included programs                                                                                                                                         |
| ---------------------- | --------: | ---------: | --------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |        11 |          0 |     unavailable |                                                                                                                                                           |
| Application components |        10 |         10 |     unavailable | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                        |
| Benchmark games        |        14 |         13 |     unavailable | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `primes`, `quicksort`, `spectral_norm`, `deriv` |
| Microbenchmarks        |        12 |          9 |     unavailable | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                      |

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                  | Current rows | Audited current rows | Build flags  | Runtime flags |
| -------------------- | ---------------------------------------- | ------------------------- | ------------ | -------------------- | ------------ | ------------- |
| Darklang             | ff91f92bbe69fc781624b248f1363c018e2acaaa | 2027-01-01T16:31:59+00:00 | 47/47        | 32/47                | not recorded | not recorded  |
| Rust                 | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| Haskell              | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| Python               | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| Node                 | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| Roc                  | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| OCaml 5              | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| Koka                 | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |
| Darklang interpreter | not recorded                             | not recorded              | 0/47         | 0/0                  | not recorded | not recorded  |

Audited means the implementation's algorithm and source have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |   Darklang |         Rust |                Haskell |       Python |                   Node |          Roc |                OCaml 5 |                   Koka | Darklang interpreter |
| --------------- | ---------: | -----------: | ---------------------: | -----------: | ---------------------: | -----------: | ---------------------: | ---------------------: | -------------------: |
| ackermann       |  1,894,005 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| binary_trees    |    794,859 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| collatz         |    300,287 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| edigits         |    615,322 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| factorial       |      3,160 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fannkuch        |    125,541 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fasta           |    217,668 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fft             |    658,944 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fib             |    264,212 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| huffman         |    864,470 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| leibniz         |    851,869 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| mandelbrot      |    949,714 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| matmul          |     17,455 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| merkletrees     |    606,575 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| myers_diff      |    430,655 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nbody           |    106,468 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nqueen          |    342,365 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nsieve          |     90,395 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| pisum           |     83,275 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| primes          |     57,401 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| quicksort       |     77,311 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| raytracer       |    532,089 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| regex_lite      |    119,958 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| spectral_norm   |     56,510 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| string_equality |    589,698 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| sum_to_n        |     52,831 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tak             | 48,001,373 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tinytemplate    | 43,448,120 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| warden          |     98,549 | not measured |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| astar           |    112,969 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_decode   |     31,152 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_encode   |     25,677 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| constant_fold   |    204,617 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| deriv           |     99,993 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| dissimilar      |    719,112 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| jql             |     92,918 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| json_decode     |  1,787,150 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| lru             |  4,322,657 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| pulldown_cmark  |    242,280 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| words_trie      |    518,552 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| search_engine   |  3,950,323 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| csv_analytics   |  5,273,831 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| css_minify      |  1,975,194 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| source_stats    |  3,498,582 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| python_lint     |  5,223,698 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| js_minify       |  5,422,798 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| svg_render      |  5,240,388 | not measured | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |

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
| search_engine   | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| csv_analytics   | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| css_minify      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| source_stats    | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| python_lint     | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| js_minify       | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| svg_render      | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |        11/11 | incomplete |
| Rust                 |         unavailable |        unavailable |         0/11 | incomplete |
| Haskell              |         unavailable |        unavailable |         0/11 | incomplete |
| Python               |         unavailable |        unavailable |         0/11 | incomplete |
| Node                 |         unavailable |        unavailable |         0/11 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/11 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/11 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/11 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/11 | incomplete |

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

### All 47 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |         unavailable |        unavailable |        47/47 | incomplete |
| Rust                 |         unavailable |        unavailable |         0/47 | incomplete |
| Haskell              |         unavailable |        unavailable |         0/47 | incomplete |
| Python               |         unavailable |        unavailable |         0/47 | incomplete |
| Node                 |         unavailable |        unavailable |         0/47 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/47 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/47 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/47 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/47 | incomplete |
