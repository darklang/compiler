# arm64-quick-cachegrind comparison

Architecture: `arm64`. Profile: `quick`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `f83eb41389ea2dbe7bca46c3e7bcd9b55cd9ab44857f43578d8e74c57a0c0fe5`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Each geometric mean requires a current, audited Darklang/Rust pair for every workload.

| Suite                  | Workloads | Audited Rust pairs | Darklang / Rust | Programs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ---------------------- | --------: | -----------------: | --------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |        11 |                 11 |          4.581x | `tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| Application components |        10 |                 10 |          0.898x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Benchmark games        |        14 |                 14 |          0.376x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Microbenchmarks        |        12 |                 12 |          0.378x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| All workloads          |        47 |                 47 |          0.813x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render` |

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags |
| -------------------- | ---------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------- |
| Darklang             | ff91f92bbe69fc781624b248f1363c018e2acaaa | 2027-01-01T16:31:59+00:00        | 47/47        | 47/47                | not recorded                                             | not recorded  |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)     | 2027-01-01T18:45:43.082636+00:00 | 47/47        | 47/47                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded  |
| Haskell              | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |
| Python               | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |
| Node                 | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |
| Roc                  | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |
| OCaml 5              | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |
| Koka                 | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |
| Darklang interpreter | not recorded                             | not recorded                     | 0/47         | 0/0                  | not recorded                                             | not recorded  |

Audited means the measured workload and implementation sources have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |   Darklang |       Rust |                Haskell |       Python |                   Node |          Roc |                OCaml 5 |                   Koka | Darklang interpreter |
| --------------- | ---------: | ---------: | ---------------------: | -----------: | ---------------------: | -----------: | ---------------------: | ---------------------: | -------------------: |
| ackermann       |  1,894,005 |  1,640,134 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| binary_trees    |    794,859 |  4,913,394 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| collatz         |    300,287 |    688,445 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| edigits         |    615,322 |    283,128 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| factorial       |      3,160 |    271,503 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fannkuch        |    125,541 |    265,966 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fasta           |    217,668 |    288,127 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fft             |    658,944 |    448,811 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fib             |    264,212 |    455,859 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| huffman         |    864,470 |    353,464 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| leibniz         |    851,869 |    960,744 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| mandelbrot      |    949,714 |  1,034,861 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| matmul          |     17,455 |    267,386 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| merkletrees     |    606,575 |    617,543 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| myers_diff      |    430,655 |    461,903 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nbody           |    106,468 |    305,338 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nqueen          |    342,365 |    545,589 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nsieve          |     90,395 |    264,103 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| pisum           |     83,275 |    344,641 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| primes          |     57,401 |    312,746 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| quicksort       |     77,311 |    280,870 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| raytracer       |    532,089 |    402,106 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| regex_lite      |    119,958 |    316,248 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| spectral_norm   |     56,510 |    270,577 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| string_equality |    589,698 |    873,731 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| sum_to_n        |     52,831 |    264,545 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tak             | 48,001,373 | 39,348,874 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tinytemplate    | 43,448,120 |    610,827 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| warden          |     98,549 |    269,916 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| astar           |    112,969 |    296,108 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_decode   |     31,152 |    266,562 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_encode   |     25,677 |    268,532 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| constant_fold   |    204,617 |    981,205 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| deriv           |     99,993 |    522,051 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| dissimilar      |    719,112 |    411,557 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| jql             |     92,918 |    357,926 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| json_decode     |  1,787,150 |    277,962 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| lru             |  4,322,657 |  1,045,203 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| pulldown_cmark  |    242,280 |    323,090 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| words_trie      |    518,552 |    306,598 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| search_engine   |  3,950,323 |    961,260 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| csv_analytics   |  5,273,831 |    580,385 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| css_minify      |  1,975,194 |    585,069 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| source_stats    |  3,498,582 |    370,887 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| python_lint     |  5,223,698 |    519,449 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| js_minify       |  5,422,798 |    504,587 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| svg_render      |  5,240,388 |    873,465 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.155x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    |   0.162x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         |   0.436x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         |   2.173x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       |   0.012x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        |   0.472x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           |   0.755x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             |   1.468x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             |   0.580x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         |   2.446x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         |   0.887x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      |   0.918x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          |   0.065x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     |   0.982x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      |   0.932x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           |   0.349x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          |   0.628x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          |   0.342x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           |   0.242x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          |   0.184x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       |   0.275x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       |   1.323x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      |   0.379x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   |   0.209x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality |   0.675x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        |   0.200x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             |   1.220x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    |  71.130x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          |   0.365x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| astar           |   0.382x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| base64_decode   |   0.117x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| base64_encode   |   0.096x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| constant_fold   |   0.209x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| deriv           |   0.192x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| dissimilar      |   1.747x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| jql             |   0.260x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| json_decode     |   6.429x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| lru             |   4.136x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pulldown_cmark  |   0.750x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| words_trie      |   1.691x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| search_engine   |   4.110x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| csv_analytics   |   9.087x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| css_minify      |   3.376x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| source_stats    |   9.433x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| python_lint     |  10.056x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| js_minify       |  10.747x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| svg_render      |   6.000x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              4.581x |         75,087,244 |        11/11 | audited    |
| Rust                 |              1.000x |          6,098,502 |        11/11 | audited    |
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
| Darklang             |              0.898x |          7,863,460 |        10/10 | audited    |
| Rust                 |              1.000x |          4,881,562 |        10/10 | audited    |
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
| Darklang             |              0.376x |          4,157,577 |        14/14 | audited    |
| Rust                 |              1.000x |         10,171,679 |        14/14 | audited    |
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
| Darklang             |              0.378x |         53,884,689 |        12/12 | audited    |
| Rust                 |              1.000x |         45,661,532 |        12/12 | audited    |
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
| Darklang             |              0.813x |        140,992,970 |        47/47 | audited    |
| Rust                 |              1.000x |         66,813,275 |        47/47 | audited    |
| Haskell              |         unavailable |        unavailable |         0/47 | incomplete |
| Python               |         unavailable |        unavailable |         0/47 | incomplete |
| Node                 |         unavailable |        unavailable |         0/47 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/47 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/47 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/47 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/47 | incomplete |
