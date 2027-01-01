# arm64-full-cachegrind comparison

Architecture: `arm64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `e800b43ad1782d259ddff7ed589b5e3a57c2413e7ee718ed4536d8cc6f47002d`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Each geometric mean requires a current, audited Darklang/Rust pair for every workload.

| Suite                  | Workloads | Audited Rust pairs | Darklang / Rust | Programs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ---------------------- | --------: | -----------------: | --------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |        11 |                 11 |          6.787x | `tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| Application components |        10 |                 10 |          1.780x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Benchmark games        |        14 |                 14 |          1.316x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Microbenchmarks        |        12 |                 12 |          0.352x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| All workloads          |        47 |                 47 |          1.472x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render` |

## Stored versions and coverage

| Language             | Version / compiler commit                                                          | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags       |
| -------------------- | ---------------------------------------------------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------------- |
| Darklang             | 4049a0886aaf20a20f4cc3dd9d1525390eaed4a6                                           | 2027-01-01T20:27:56.937Z         | 47/47        | 47/47                | not recorded                                             | not recorded        |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)                                               | 2027-01-01T17:58:40.385654+00:00 | 47/47        | 47/47                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded        |
| Haskell              | The Glorious Glasgow Haskell Compilation System, version 9.10.3                    | 2027-01-01T16:31:42.189403+00:00 | 29/47        | 0/29                 | -O2, -j1, -fno-full-laziness                             | not recorded        |
| Python               | Python 3.14.4                                                                      | 2027-01-01T17:59:26.979315+00:00 | 47/47        | 0/47                 | not recorded                                             | not recorded        |
| Node                 | v26.15.1                                                                           | 2027-01-01T16:42:31.430245+00:00 | 29/47        | 0/29                 | not recorded                                             | --stack-size=400000 |
| Roc                  | roc nightly pre-release, built from commit d73ea10 on Tue Sep  9 09:05:23 UTC 2025 | 2027-01-01T18:01:04.810210+00:00 | 47/47        | 0/47                 | build, --optimize, --max-threads=1                       | not recorded        |
| OCaml 5              | 5.4.0                                                                              | 2027-01-01T16:29:08.113006+00:00 | 29/47        | 0/29                 | -O3                                                      | not recorded        |
| Koka                 | Koka 3.2.9, 05:27:12 Sep 18 2026 (ghc release version)                             | 2027-01-01T16:39:49.422031+00:00 | 29/47        | 0/29                 | -O2, --compile, --target=c, --jobs=1                     | not recorded        |
| Darklang interpreter | Darklang CLI alpha-0b3888d (unable to check for updates)                           | 2026-09-30T23:50:09.003682+00:00 | 0/47         | 0/0                  | not recorded                                             | not recorded        |

Haskell provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Roc provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Koka provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Darklang interpreter provenance: Shared Dark sources adapted for interpreter CLI arguments and compatibility syntax; private prepared rundir per workload.

Audited means the measured workload and implementation sources have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |   Darklang |      Rust |                Haskell |      Python |                   Node |        Roc |                OCaml 5 |                   Koka |             Darklang interpreter |
| --------------- | ---------: | --------: | ---------------------: | ----------: | ---------------------: | ---------: | ---------------------: | ---------------------: | -------------------------------: |
| ackermann       |  1,893,967 | 1,640,155 |              2,588,456 | 132,246,780 |            532,354,769 |  1,854,463 |              3,042,172 |              3,773,830 | 289,145,313,294 (stale workload) |
| binary_trees    |    665,982 | 4,182,165 |              1,125,274 |  56,896,749 |            525,015,059 |  4,244,363 |                681,746 |              1,274,687 |   5,814,696,606 (stale workload) |
| collatz         |  1,914,715 | 3,031,450 |              5,258,255 | 326,361,303 |            536,907,571 |  3,976,667 |             10,043,870 |             12,720,765 | 425,260,861,507 (stale workload) |
| edigits         |  1,893,188 |   340,443 |             12,251,160 |  40,504,888 |            530,423,205 |    785,528 |                771,919 |              1,991,365 |   1,522,774,854 (stale workload) |
| factorial       |      3,026 |   264,452 |                608,583 |  35,356,700 |            519,443,326 |    219,894 |                547,881 |                513,726 |   5,357,225,486 (stale workload) |
| fannkuch        |  6,946,775 |   448,334 |                736,582 |  46,601,794 |            523,947,535 |  2,496,896 |                894,962 |              4,306,634 |   6,033,536,974 (stale workload) |
| fasta           |    981,264 |   376,552 |             14,497,156 |  53,767,246 |            538,519,105 |  1,074,892 |              9,034,936 |              5,876,056 |   6,014,617,633 (stale workload) |
| fft             |    658,654 |   448,823 |                971,519 |  38,362,653 |            521,553,427 |    428,983 |                724,326 |              1,135,863 |       278,252,826 (stale source) |
| fib             |    689,280 |   767,887 |              1,598,049 |  61,573,892 |            523,957,615 |    848,911 |              1,463,361 |              1,711,398 |  14,454,720,917 (stale workload) |
| huffman         |  5,347,237 |   867,237 |             13,080,728 | 100,239,869 |            552,105,991 | 11,684,368 |              4,337,977 |              8,672,925 |   8,317,129,570 (stale workload) |
| leibniz         |    851,850 |   960,748 |              2,499,156 | 140,590,699 |            534,163,014 |  5,522,986 |              3,142,521 |             10,212,626 | 147,544,535,529 (stale workload) |
| mandelbrot      |  1,550,051 | 1,522,254 |             16,154,283 | 172,779,847 |            538,156,239 |  1,726,041 |              3,299,170 |              2,990,872 |  75,903,469,772 (stale workload) |
| matmul          |    384,282 |   313,322 |                812,655 |  38,399,923 |            531,051,895 |    547,696 |                646,889 |                972,274 |   2,849,175,849 (stale workload) |
| merkletrees     |    485,901 |   547,026 |              2,641,656 | 286,330,103 |            648,446,242 | 10,098,270 |              3,120,556 |             14,383,007 |  46,987,635,452 (stale workload) |
| myers_diff      |    939,556 |   681,326 |              2,019,392 |  43,160,565 |            534,349,056 |  5,087,238 |              1,887,787 |              4,606,595 |    49,678,067,699 (stale source) |
| nbody           |  1,037,589 |   659,962 |              1,630,230 | 128,607,346 |            552,386,620 |  3,211,143 |              1,781,318 |             19,997,456 |  24,304,253,249 (stale workload) |
| nqueen          |  1,470,208 | 1,465,553 |              2,368,137 | 131,112,097 |            534,487,382 | 63,362,290 |              2,944,683 |              2,020,569 |  18,125,344,494 (stale workload) |
| nsieve          |    130,474 |   282,921 |                689,257 |  36,401,678 |            521,934,884 |    265,644 |                596,256 |                854,720 |   1,356,945,184 (stale workload) |
| pisum           |     82,949 |   344,593 |                740,373 |  42,615,574 |            524,702,530 |    763,359 |                706,921 |              1,320,787 |   4,600,202,460 (stale workload) |
| primes          |    435,740 |   696,274 |              2,009,082 |  57,385,787 |            536,358,820 |    835,929 |              3,572,819 |             13,460,482 |   4,415,323,348 (stale workload) |
| quicksort       |  2,133,716 |   834,415 |              1,726,662 |  42,838,050 |            537,299,128 |    644,646 |              4,052,619 |              1,955,099 |   3,248,091,566 (stale workload) |
| raytracer       |  1,477,268 |   648,545 |              1,783,331 | 274,444,972 |            553,742,062 |  1,398,546 |              3,082,438 |             31,720,044 |  32,144,683,021 (stale workload) |
| regex_lite      |    325,415 |   412,808 |                871,882 |  56,100,975 |            525,223,900 |    476,693 |                689,558 |                891,962 |       382,682,381 (stale source) |
| spectral_norm   |  1,092,817 |   403,820 |                879,354 |  56,185,350 |            530,144,754 |  1,627,437 |              1,193,098 |              3,834,042 |  49,626,407,032 (stale workload) |
| string_equality |     12,025 |   276,261 |                693,553 |  35,619,051 |            518,379,432 |    230,745 |                551,980 |                533,306 |     769,239,043 (stale workload) |
| sum_to_n        |     52,745 |   264,541 |                698,996 |  44,606,142 |            522,686,431 |    259,623 |                636,713 |                599,177 |  26,390,505,010 (stale workload) |
| tak             |  1,228,798 | 1,265,266 |              1,740,991 |  63,014,685 |            531,496,741 |  1,137,797 |              1,819,208 |              2,275,946 | 474,568,017,657 (stale workload) |
| tinytemplate    | 24,692,109 |   412,477 |              2,168,968 |  65,386,220 |            528,913,705 |  1,251,758 |              1,260,737 |              2,848,813 |     5,677,129,280 (stale source) |
| warden          |    231,412 |   274,085 |                738,640 |  58,196,646 |            523,146,883 |    249,858 |                647,666 |                582,438 |       292,693,946 (stale source) |
| astar           |  2,101,292 |   578,766 | missing implementation |  41,399,594 | missing implementation |  1,783,193 | missing implementation | missing implementation |                     not measured |
| base64_decode   |    220,502 |   278,197 | missing implementation |  36,541,054 | missing implementation |    352,273 | missing implementation | missing implementation |                     not measured |
| base64_encode   |    178,296 |   277,367 | missing implementation |  36,563,379 | missing implementation |    373,118 | missing implementation | missing implementation |                     not measured |
| constant_fold   |    896,091 | 3,644,026 | missing implementation |  50,249,171 | missing implementation |  1,558,269 | missing implementation | missing implementation |                     not measured |
| deriv           |  2,509,256 | 6,701,394 | missing implementation | 130,107,558 | missing implementation |  6,970,944 | missing implementation | missing implementation |                     not measured |
| dissimilar      |  1,561,248 |   567,276 | missing implementation |  52,410,503 | missing implementation |  1,729,049 | missing implementation | missing implementation |                     not measured |
| jql             |    513,867 |   992,719 | missing implementation |  60,904,699 | missing implementation |    696,898 | missing implementation | missing implementation |                     not measured |
| json_decode     |    150,322 |   283,150 | missing implementation |  84,052,038 | missing implementation |    309,560 | missing implementation | missing implementation |                     not measured |
| lru             |  1,856,108 |   497,164 | missing implementation |  44,374,754 | missing implementation |  1,550,871 | missing implementation | missing implementation |                     not measured |
| pulldown_cmark  |  1,489,095 |   423,927 | missing implementation |  64,922,674 | missing implementation |    586,744 | missing implementation | missing implementation |                     not measured |
| words_trie      |  2,676,986 |   527,405 | missing implementation |  40,727,215 | missing implementation |  2,011,009 | missing implementation | missing implementation |                     not measured |
| search_engine   | 35,281,371 | 4,187,121 | missing implementation |  56,935,294 | missing implementation |  8,451,224 | missing implementation | missing implementation |                     not measured |
| csv_analytics   |  9,990,361 |   811,128 | missing implementation |  46,694,025 | missing implementation |  1,514,752 | missing implementation | missing implementation |                     not measured |
| css_minify      |  3,477,266 |   835,567 | missing implementation |  43,603,283 | missing implementation |  1,712,478 | missing implementation | missing implementation |                     not measured |
| source_stats    |  6,888,108 |   469,668 | missing implementation |  50,050,621 | missing implementation |  1,258,761 | missing implementation | missing implementation |                     not measured |
| python_lint     |  6,905,339 |   601,230 | missing implementation |  38,938,190 | missing implementation |  1,203,454 | missing implementation | missing implementation |                     not measured |
| js_minify       | 10,895,750 |   749,672 | missing implementation |  65,488,292 | missing implementation |  1,614,613 | missing implementation | missing implementation |                     not measured |
| svg_render      |  5,885,336 | 1,323,791 | missing implementation | 156,978,333 | missing implementation |  2,839,896 | missing implementation | missing implementation |                     not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |   Python |        Node |     Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | -------: | ----------: | ------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.155x | 1.000x |      1.578x |  80.631x |    324.576x |  1.131x |      1.855x |      2.301x |          unavailable |
| binary_trees    |   0.159x | 1.000x |      0.269x |  13.605x |    125.537x |  1.015x |      0.163x |      0.305x |          unavailable |
| collatz         |   0.632x | 1.000x |      1.735x | 107.658x |    177.112x |  1.312x |      3.313x |      4.196x |          unavailable |
| edigits         |   5.561x | 1.000x |     35.986x | 118.977x |   1558.038x |  2.307x |      2.267x |      5.849x |          unavailable |
| factorial       |   0.011x | 1.000x |      2.301x | 133.698x |   1964.225x |  0.832x |      2.072x |      1.943x |          unavailable |
| fannkuch        |  15.495x | 1.000x |      1.643x | 103.944x |   1168.654x |  5.569x |      1.996x |      9.606x |          unavailable |
| fasta           |   2.606x | 1.000x |     38.500x | 142.788x |   1430.132x |  2.855x |     23.994x |     15.605x |          unavailable |
| fft             |   1.468x | 1.000x |      2.165x |  85.474x |   1162.047x |  0.956x |      1.614x |      2.531x |          unavailable |
| fib             |   0.898x | 1.000x |      2.081x |  80.186x |    682.337x |  1.106x |      1.906x |      2.229x |          unavailable |
| huffman         |   6.166x | 1.000x |     15.083x | 115.585x |    636.626x | 13.473x |      5.002x |     10.001x |          unavailable |
| leibniz         |   0.887x | 1.000x |      2.601x | 146.335x |    555.987x |  5.749x |      3.271x |     10.630x |          unavailable |
| mandelbrot      |   1.018x | 1.000x |     10.612x | 113.503x |    353.526x |  1.134x |      2.167x |      1.965x |          unavailable |
| matmul          |   1.226x | 1.000x |      2.594x | 122.557x |   1694.908x |  1.748x |      2.065x |      3.103x |          unavailable |
| merkletrees     |   0.888x | 1.000x |      4.829x | 523.431x |   1185.403x | 18.460x |      5.705x |     26.293x |          unavailable |
| myers_diff      |   1.379x | 1.000x |      2.964x |  63.348x |    784.278x |  7.467x |      2.771x |      6.761x |          unavailable |
| nbody           |   1.572x | 1.000x |      2.470x | 194.871x |    836.998x |  4.866x |      2.699x |     30.301x |          unavailable |
| nqueen          |   1.003x | 1.000x |      1.616x |  89.463x |    364.700x | 43.234x |      2.009x |      1.379x |          unavailable |
| nsieve          |   0.461x | 1.000x |      2.436x | 128.664x |   1844.808x |  0.939x |      2.107x |      3.021x |          unavailable |
| pisum           |   0.241x | 1.000x |      2.149x | 123.669x |   1522.673x |  2.215x |      2.051x |      3.833x |          unavailable |
| primes          |   0.626x | 1.000x |      2.885x |  82.418x |    770.327x |  1.201x |      5.131x |     19.332x |          unavailable |
| quicksort       |   2.557x | 1.000x |      2.069x |  51.339x |    643.923x |  0.773x |      4.857x |      2.343x |          unavailable |
| raytracer       |   2.278x | 1.000x |      2.750x | 423.170x |    853.822x |  2.156x |      4.753x |     48.910x |          unavailable |
| regex_lite      |   0.788x | 1.000x |      2.112x | 135.901x |   1272.320x |  1.155x |      1.670x |      2.161x |          unavailable |
| spectral_norm   |   2.706x | 1.000x |      2.178x | 139.135x |   1312.824x |  4.030x |      2.955x |      9.494x |          unavailable |
| string_equality |   0.044x | 1.000x |      2.510x | 128.933x |   1876.412x |  0.835x |      1.998x |      1.930x |          unavailable |
| sum_to_n        |   0.199x | 1.000x |      2.642x | 168.617x |   1975.824x |  0.981x |      2.407x |      2.265x |          unavailable |
| tak             |   0.971x | 1.000x |      1.376x |  49.804x |    420.067x |  0.899x |      1.438x |      1.799x |          unavailable |
| tinytemplate    |  59.863x | 1.000x |      5.258x | 158.521x |   1282.287x |  3.035x |      3.057x |      6.907x |          unavailable |
| warden          |   0.844x | 1.000x |      2.695x | 212.331x |   1908.703x |  0.912x |      2.363x |      2.125x |          unavailable |
| astar           |   3.631x | 1.000x | unavailable |  71.531x | unavailable |  3.081x | unavailable | unavailable |          unavailable |
| base64_decode   |   0.793x | 1.000x | unavailable | 131.350x | unavailable |  1.266x | unavailable | unavailable |          unavailable |
| base64_encode   |   0.643x | 1.000x | unavailable | 131.823x | unavailable |  1.345x | unavailable | unavailable |          unavailable |
| constant_fold   |   0.246x | 1.000x | unavailable |  13.789x | unavailable |  0.428x | unavailable | unavailable |          unavailable |
| deriv           |   0.374x | 1.000x | unavailable |  19.415x | unavailable |  1.040x | unavailable | unavailable |          unavailable |
| dissimilar      |   2.752x | 1.000x | unavailable |  92.390x | unavailable |  3.048x | unavailable | unavailable |          unavailable |
| jql             |   0.518x | 1.000x | unavailable |  61.351x | unavailable |  0.702x | unavailable | unavailable |          unavailable |
| json_decode     |   0.531x | 1.000x | unavailable | 296.846x | unavailable |  1.093x | unavailable | unavailable |          unavailable |
| lru             |   3.733x | 1.000x | unavailable |  89.256x | unavailable |  3.119x | unavailable | unavailable |          unavailable |
| pulldown_cmark  |   3.513x | 1.000x | unavailable | 153.146x | unavailable |  1.384x | unavailable | unavailable |          unavailable |
| words_trie      |   5.076x | 1.000x | unavailable |  77.222x | unavailable |  3.813x | unavailable | unavailable |          unavailable |
| search_engine   |   8.426x | 1.000x | unavailable |  13.598x | unavailable |  2.018x | unavailable | unavailable |          unavailable |
| csv_analytics   |  12.317x | 1.000x | unavailable |  57.567x | unavailable |  1.867x | unavailable | unavailable |          unavailable |
| css_minify      |   4.162x | 1.000x | unavailable |  52.184x | unavailable |  2.049x | unavailable | unavailable |          unavailable |
| source_stats    |  14.666x | 1.000x | unavailable | 106.566x | unavailable |  2.680x | unavailable | unavailable |          unavailable |
| python_lint     |  11.485x | 1.000x | unavailable |  64.764x | unavailable |  2.002x | unavailable | unavailable |          unavailable |
| js_minify       |  14.534x | 1.000x | unavailable |  87.356x | unavailable |  2.154x | unavailable | unavailable |          unavailable |
| svg_render      |   4.446x | 1.000x | unavailable | 118.582x | unavailable |  2.145x | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              6.787x |        107,579,850 |        11/11 | audited    |
| Rust                 |              1.000x |         11,374,576 |        11/11 | audited    |
| Haskell              |         unavailable |        unavailable |         1/11 | incomplete |
| Python               |             74.662x |        702,312,134 |        11/11 | unaudited  |
| Node                 |         unavailable |        unavailable |         1/11 | incomplete |
| Roc                  |              1.969x |         22,859,627 |        11/11 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         1/11 | incomplete |
| Koka                 |         unavailable |        unavailable |         1/11 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/11 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              1.780x |         16,510,019 |        10/10 | audited    |
| Rust                 |              1.000x |          8,580,185 |        10/10 | audited    |
| Haskell              |         unavailable |        unavailable |         6/10 | incomplete |
| Python               |             93.662x |        747,256,414 |        10/10 | unaudited  |
| Node                 |         unavailable |        unavailable |         6/10 | incomplete |
| Roc                  |              2.256x |         26,229,028 |        10/10 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         6/10 | incomplete |
| Koka                 |         unavailable |        unavailable |         6/10 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/10 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              1.316x |         21,717,243 |        14/14 | audited    |
| Rust                 |              1.000x |         18,774,435 |        14/14 | audited    |
| Haskell              |         unavailable |        unavailable |        13/14 | incomplete |
| Python               |             94.433x |      1,277,918,416 |        14/14 | unaudited  |
| Node                 |         unavailable |        unavailable |        13/14 | incomplete |
| Roc                  |              2.691x |         97,891,719 |        14/14 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        13/14 | incomplete |
| Koka                 |         unavailable |        unavailable |        13/14 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/14 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              0.352x |          7,278,475 |        12/12 | audited    |
| Rust                 |              1.000x |          9,654,067 |        12/12 | audited    |
| Haskell              |         unavailable |        unavailable |         9/12 | incomplete |
| Python               |            120.500x |      1,039,141,297 |        12/12 | unaudited  |
| Node                 |         unavailable |        unavailable |         9/12 | incomplete |
| Roc                  |              1.302x |         15,849,396 |        12/12 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         9/12 | incomplete |
| Koka                 |         unavailable |        unavailable |         9/12 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/12 | incomplete |

### All 47 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              1.472x |        153,085,587 |        47/47 | audited    |
| Rust                 |              1.000x |         48,383,263 |        47/47 | audited    |
| Haskell              |         unavailable |        unavailable |        29/47 | incomplete |
| Python               |             94.955x |      3,766,628,261 |        47/47 | unaudited  |
| Node                 |         unavailable |        unavailable |        29/47 | incomplete |
| Roc                  |              2.002x |        162,829,770 |        47/47 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        29/47 | incomplete |
| Koka                 |         unavailable |        unavailable |        29/47 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/47 | incomplete |
