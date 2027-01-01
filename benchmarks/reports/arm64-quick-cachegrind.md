# arm64-quick-cachegrind comparison

Architecture: `arm64`. Profile: `quick`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `876309b4f669f820fb71dc3aa50e0b8c439a61d9874c3ab8f2b2c438f6d27995`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Each geometric mean requires a current, audited Darklang/Rust pair for every workload.

| Suite                  | Workloads | Audited Rust pairs | Darklang / Rust | Programs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ---------------------- | --------: | -----------------: | --------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |        11 |                 11 |          4.479x | `tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| Application components |        10 |                 10 |          0.653x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Benchmark games        |        14 |                 14 |          0.316x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Microbenchmarks        |        12 |                 12 |          0.151x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| All workloads          |        47 |                 47 |          0.568x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render` |

## Stored versions and coverage

| Language             | Version / compiler commit                | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags |
| -------------------- | ---------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------- |
| Darklang             | 87ff85423b3415e64ceb16fe3254146c350064cb | 2027-01-01T19:29:26+00:00        | 47/47        | 47/47                | not recorded                                             | not recorded  |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)     | 2027-01-01T19:09:22.258715+00:00 | 47/47        | 47/47                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded  |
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

| Benchmark       |   Darklang |      Rust |                Haskell |       Python |                   Node |          Roc |                OCaml 5 |                   Koka | Darklang interpreter |
| --------------- | ---------: | --------: | ---------------------: | -----------: | ---------------------: | -----------: | ---------------------: | ---------------------: | -------------------: |
| ackermann       |    467,752 |   602,815 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| binary_trees    |    168,318 | 1,195,185 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| collatz         |    300,268 |   688,456 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| edigits         |    615,284 |   283,136 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| factorial       |      3,026 |   264,452 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fannkuch        |    125,250 |   265,970 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fasta           |    217,651 |   288,142 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fft             |    115,323 |   333,712 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| fib             |    264,193 |   455,842 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| huffman         |    522,268 |   324,644 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| leibniz         |     86,802 |   330,735 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| mandelbrot      |    392,548 |   582,691 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| matmul          |     17,436 |   267,386 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| merkletrees     |    123,405 |   335,058 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| myers_diff      |    441,814 |   461,943 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nbody           |    106,041 |   305,353 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nqueen          |     84,749 |   332,199 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| nsieve          |     85,293 |   264,111 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| pisum           |     10,901 |   272,573 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| primes          |     57,382 |   312,750 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| quicksort       |     77,217 |   280,874 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| raytracer       |    530,745 |   402,100 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| regex_lite      |    119,836 |   316,242 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| spectral_norm   |     56,472 |   270,554 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| string_equality |     12,025 |   276,261 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| sum_to_n        |      7,651 |   264,503 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tak             |     37,633 |   295,552 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| tinytemplate    | 20,939,182 |   363,459 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| warden          |     95,703 |   269,924 |           not measured | not measured |           not measured | not measured |           not measured |           not measured |         not measured |
| astar           |    108,840 |   296,123 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_decode   |     31,128 |   266,545 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| base64_encode   |     25,658 |   268,515 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| constant_fold   |    203,502 |   981,226 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| deriv           |     98,293 |   522,066 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| dissimilar      |    702,300 |   411,560 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| jql             |     92,214 |   357,918 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| json_decode     |    896,600 |   273,029 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| lru             |    398,041 |   342,052 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| pulldown_cmark  |    242,145 |   323,066 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| words_trie      |    518,354 |   306,626 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| search_engine   |  3,950,188 |   961,271 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| csv_analytics   |  5,273,182 |   580,392 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| css_minify      |  1,972,075 |   585,071 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| source_stats    |  3,487,853 |   370,873 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| python_lint     |  5,221,463 |   519,440 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| js_minify       |  5,421,481 |   504,575 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |
| svg_render      |  5,239,383 |   873,482 | missing implementation | not measured | missing implementation | not measured | missing implementation | missing implementation |         not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |      Python |        Node |         Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | ----------: | ----------: | ----------: | ----------: | ----------: | -------------------: |
| ackermann       |   0.776x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| binary_trees    |   0.141x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| collatz         |   0.436x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| edigits         |   2.173x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| factorial       |   0.011x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fannkuch        |   0.471x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fasta           |   0.755x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fft             |   0.346x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| fib             |   0.580x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| huffman         |   1.609x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| leibniz         |   0.262x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| mandelbrot      |   0.674x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| matmul          |   0.065x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| merkletrees     |   0.368x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| myers_diff      |   0.956x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nbody           |   0.347x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nqueen          |   0.255x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| nsieve          |   0.323x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pisum           |   0.040x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| primes          |   0.183x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| quicksort       |   0.275x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| raytracer       |   1.320x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| regex_lite      |   0.379x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| spectral_norm   |   0.209x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| string_equality |   0.044x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| sum_to_n        |   0.029x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tak             |   0.127x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| tinytemplate    |  57.611x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| warden          |   0.355x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| astar           |   0.368x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| base64_decode   |   0.117x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| base64_encode   |   0.096x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| constant_fold   |   0.207x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| deriv           |   0.188x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| dissimilar      |   1.706x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| jql             |   0.258x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| json_decode     |   3.284x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| lru             |   1.164x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| pulldown_cmark  |   0.750x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| words_trie      |   1.691x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| search_engine   |   4.109x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| csv_analytics   |   9.086x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| css_minify      |   3.371x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| source_stats    |   9.404x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| python_lint     |  10.052x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| js_minify       |  10.745x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |
| svg_render      |   5.998x | 1.000x | unavailable | unavailable | unavailable | unavailable | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              4.479x |         52,541,466 |        11/11 | audited    |
| Rust                 |              1.000x |          5,851,107 |        11/11 | audited    |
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
| Darklang             |              0.653x |          3,054,426 |        10/10 | audited    |
| Rust                 |              1.000x |          4,034,592 |        10/10 | audited    |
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
| Darklang             |              0.316x |          2,225,339 |        14/14 | audited    |
| Rust                 |              1.000x |          5,505,475 |        14/14 | audited    |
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
| Darklang             |              0.151x |          2,143,637 |        12/12 | audited    |
| Rust                 |              1.000x |          4,259,278 |        12/12 | audited    |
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
| Darklang             |              0.568x |         59,964,868 |        47/47 | audited    |
| Rust                 |              1.000x |         19,650,452 |        47/47 | audited    |
| Haskell              |         unavailable |        unavailable |         0/47 | incomplete |
| Python               |         unavailable |        unavailable |         0/47 | incomplete |
| Node                 |         unavailable |        unavailable |         0/47 | incomplete |
| Roc                  |         unavailable |        unavailable |         0/47 | incomplete |
| OCaml 5              |         unavailable |        unavailable |         0/47 | incomplete |
| Koka                 |         unavailable |        unavailable |         0/47 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/47 | incomplete |
