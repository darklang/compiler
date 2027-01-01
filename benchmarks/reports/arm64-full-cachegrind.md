# arm64-full-cachegrind comparison

Architecture: `arm64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `6982337dd160a3ba6e816ccbb21c00bb5ba6c94ea1a57513c0a0181c37638b9d`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Every workload counts toward Dark regressions. Only audited pairs enter the Rust geometric mean.

| Suite                  | Workloads | Rust pairs | Darklang / Rust | Included programs                                                                                                                                                   |
| ---------------------- | --------: | ---------: | --------------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |         4 |          1 |         83.327x | `tinytemplate`                                                                                                                                                      |
| Application components |        10 |         10 |          2.850x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                  |
| Benchmark games        |        14 |         14 |          3.137x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv` |
| Microbenchmarks        |        12 |          9 |          0.347x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                                |

## Stored versions and coverage

| Language             | Version / compiler commit                                                          | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags       |
| -------------------- | ---------------------------------------------------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------------- |
| Darklang             | de6c55ef4741db9aa42e3570e59217dc6e73bd19                                           | 2027-01-01T12:30:04+00:00        | 40/40        | 34/40                | not recorded                                             | not recorded        |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)                                               | 2027-01-01T02:23:24.057446+00:00 | 40/40        | 34/40                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded        |
| Haskell              | The Glorious Glasgow Haskell Compilation System, version 9.10.3                    | 2026-09-30T23:16:41.656847+00:00 | 29/40        | 0/29                 | -O2, -j1, -fno-full-laziness                             | not recorded        |
| Python               | Python 3.14.4                                                                      | 2027-01-01T02:36:44.242846+00:00 | 40/40        | 0/40                 | not recorded                                             | not recorded        |
| Node                 | v26.10.0                                                                           | 2026-09-30T22:53:19.949001+00:00 | 29/40        | 0/29                 | not recorded                                             | --stack-size=400000 |
| Roc                  | roc nightly pre-release, built from commit d73ea10 on Tue Sep  9 09:05:23 UTC 2025 | 2027-01-01T02:31:03.904033+00:00 | 40/40        | 0/40                 | build, --optimize, --max-threads=1                       | not recorded        |
| OCaml 5              | 5.4.0                                                                              | 2026-09-30T23:16:31.761763+00:00 | 29/40        | 0/29                 | -O3                                                      | not recorded        |
| Koka                 | Koka 3.2.9, 05:27:12 Sep 18 2026 (ghc release version)                             | 2026-09-30T23:07:50.973016+00:00 | 29/40        | 0/29                 | -O2, --compile, --target=c, --jobs=1                     | not recorded        |
| Darklang interpreter | Darklang CLI alpha-0b3888d (unable to check for updates)                           | 2026-09-30T23:50:09.003682+00:00 | 0/40         | 0/0                  | not recorded                                             | not recorded        |

Haskell provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Roc provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Koka provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Darklang interpreter provenance: Shared Dark sources adapted for interpreter CLI arguments and compatibility syntax; private prepared rundir per workload.

Audited means the implementation's algorithm and source have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |    Darklang |        Rust |                Haskell |         Python |                   Node |         Roc |                OCaml 5 |                   Koka |           Darklang interpreter |
| --------------- | ----------: | ----------: | ---------------------: | -------------: | ---------------------: | ----------: | ---------------------: | ---------------------: | -----------------------------: |
| ackermann       | 122,786,112 |  89,563,184 |            233,400,994 |  7,435,452,242 |          1,516,835,463 | 106,274,661 |            162,424,125 |            212,597,040 | 289,145,313,294 (stale source) |
| binary_trees    |  10,324,456 |  63,866,768 |              8,898,851 |    340,969,472 |            582,470,517 |  65,692,463 |              2,707,513 |             12,819,368 |   5,814,696,606 (stale source) |
| collatz         |  52,265,349 |  76,637,872 |            128,727,727 |  8,205,660,453 |            833,796,066 | 102,248,674 |            259,426,181 |            335,589,458 | 425,260,861,507 (stale source) |
| edigits         |  10,670,284 |     659,337 |            265,141,921 |     59,144,471 |            562,343,833 |   2,701,477 |              1,713,357 |              7,796,510 |   1,522,774,854 (stale source) |
| factorial       |       3,359 |     974,701 |            125,292,326 |    175,080,835 |            730,737,936 |   4,803,087 |             11,868,178 |             19,634,045 |   5,357,225,486 (stale source) |
| fannkuch        |  65,921,241 |   1,711,866 |              1,718,122 |    121,316,704 |            591,338,572 |  21,344,638 |              3,335,411 |             33,097,145 |   6,033,536,974 (stale source) |
| fasta           |   4,347,865 |     707,495 |             57,213,413 |    101,608,483 |            609,808,280 |   3,610,939 |             34,650,553 |             21,762,398 |   6,014,617,633 (stale source) |
| fft             |     660,162 |     449,075 |                973,158 |     38,399,248 |            536,253,760 |     429,303 |                722,584 |              1,137,083 |     278,252,826 (stale source) |
| fib             |   7,629,051 |   5,862,506 |             11,719,410 |    329,026,656 |            748,863,281 |   7,210,653 |             10,714,525 |             13,857,117 |  14,454,720,917 (stale source) |
| huffman         |  22,162,173 |   2,568,127 |             51,915,841 |    266,718,389 |            677,109,249 | 129,949,190 |             19,822,679 |             33,179,408 |   8,317,129,570 (stale source) |
| leibniz         |  17,001,990 |  14,261,024 |             38,600,186 |  2,143,133,221 |          1,452,648,330 | 106,382,095 |             50,795,138 |            194,513,856 | 147,544,535,529 (stale source) |
| mandelbrot      |  15,140,359 |  12,563,911 |            152,762,299 |  1,379,381,990 |          1,603,591,927 |  14,596,557 |             27,494,555 |             24,805,233 |  75,903,469,772 (stale source) |
| matmul          |   7,988,047 |     653,806 |              2,291,323 |     53,766,969 |            553,659,724 |   3,527,495 |              1,387,961 |              4,612,594 |   2,849,175,849 (stale source) |
| merkletrees     |   3,869,306 |   2,525,624 |             16,803,531 |  2,037,511,722 |          1,598,893,490 |  79,255,418 |             21,266,422 |            111,489,582 |  46,987,635,452 (stale source) |
| myers_diff      |   1,000,669 |     681,557 |              2,015,809 |     43,065,817 |            541,452,321 |   5,087,540 |              1,886,025 |              4,607,829 |  49,678,067,699 (stale source) |
| nbody           |  10,392,721 |   4,206,221 |             10,853,927 |    893,794,526 |          1,303,265,830 |  30,086,648 |             12,867,536 |            195,226,396 |  24,304,253,249 (stale source) |
| nqueen          |   6,923,989 |   5,917,338 |              8,914,559 |    496,965,973 |            578,875,108 | 334,832,070 |             11,932,641 |              7,613,051 |  18,125,344,494 (stale source) |
| nsieve          |   8,303,895 |     372,541 |              1,044,317 |     41,353,932 |            536,073,290 |     468,195 |                805,016 |              2,374,896 |   1,356,945,184 (stale source) |
| pisum           |     803,426 |   1,064,925 |              2,029,711 |    108,416,192 |            576,664,517 |   5,653,210 |              2,145,234 |              8,619,235 |   4,600,202,460 (stale source) |
| primes          |   1,074,307 |   1,362,377 |              4,260,329 |     87,242,656 |            774,931,671 |   1,654,947 |              8,788,415 |             29,391,711 |   4,415,323,348 (stale source) |
| quicksort       |  32,552,845 |   5,976,413 |             12,134,973 |    105,211,379 |            640,449,577 |  17,955,378 |             41,908,136 |             15,403,032 |   3,248,091,566 (stale source) |
| raytracer       |  15,975,228 |   4,071,836 |             12,276,041 |  1,812,691,364 |          1,405,135,093 |  11,652,833 |             25,835,658 |            310,136,778 |  32,144,683,021 (stale source) |
| regex_lite      |     328,613 |     413,061 |                867,990 |     56,202,507 |            531,166,575 |     476,925 |                687,752 |                893,174 |     382,682,381 (stale source) |
| spectral_norm   |  28,220,182 |   4,912,899 |              9,857,137 |    749,011,759 |            924,402,353 |  38,000,365 |             22,764,705 |            111,068,677 |  49,626,407,032 (stale source) |
| string_equality |   1,167,998 |   1,471,990 |            194,765,556 |     65,666,868 |            543,387,761 |   6,804,974 |              2,981,067 |              5,951,367 |     769,239,043 (stale source) |
| sum_to_n        |      52,990 |     264,848 |             10,940,691 |    942,207,233 |            901,837,453 |   4,251,701 |              9,547,733 |              9,589,288 |  26,390,505,010 (stale source) |
| tak             |  48,001,584 | 391,113,610 |            431,125,109 | 10,869,013,875 |          2,843,356,975 | 359,864,354 |            499,215,239 |            692,436,379 | 474,568,017,657 (stale source) |
| tinytemplate    |  34,577,249 |     414,960 |              2,164,752 |     65,352,720 |            538,603,746 |   1,252,079 |              1,258,729 |              2,850,619 |   5,677,129,280 (stale source) |
| warden          |     264,148 |     274,340 |                737,195 |     58,218,932 |            530,637,964 |     250,195 |                645,878 |                583,637 |     292,693,946 (stale source) |
| astar           |  11,881,198 |   1,778,557 | missing implementation |     61,460,895 | missing implementation |  14,643,130 | missing implementation | missing implementation |                   not measured |
| base64_decode   |   1,898,504 |     370,850 | missing implementation |     36,888,963 | missing implementation |   1,252,095 | missing implementation | missing implementation |                   not measured |
| base64_encode   |   1,447,656 |     345,424 | missing implementation |     36,726,018 | missing implementation |   1,405,942 | missing implementation | missing implementation |                   not measured |
| constant_fold   |   3,948,495 |  15,892,451 | missing implementation |     95,389,457 | missing implementation |   5,686,425 | missing implementation | missing implementation |                   not measured |
| deriv           |  15,295,591 |  38,082,719 | missing implementation |    610,416,860 | missing implementation |  40,199,576 | missing implementation | missing implementation |                   not measured |
| dissimilar      |   8,263,248 |   1,424,812 | missing implementation |    110,786,762 | missing implementation |   7,219,882 | missing implementation | missing implementation |                   not measured |
| jql             |  14,368,810 |  12,298,182 | missing implementation |     68,676,199 | missing implementation |   7,842,546 | missing implementation | missing implementation |                   not measured |
| json_decode     |  14,412,407 |     346,142 | missing implementation |     84,418,168 | missing implementation |     672,012 | missing implementation | missing implementation |                   not measured |
| lru             | 229,572,211 |   8,550,219 | missing implementation |    143,120,377 | missing implementation |  65,772,227 | missing implementation | missing implementation |                   not measured |
| pulldown_cmark  |  20,617,529 |   1,564,256 | missing implementation |     80,716,646 | missing implementation |   4,160,777 | missing implementation | missing implementation |                   not measured |
| words_trie      |  27,112,533 |   1,912,308 | missing implementation |     88,923,139 | missing implementation |  22,668,244 | missing implementation | missing implementation |                   not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |    Python |        Node |     Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | --------: | ----------: | ------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.371x | 1.000x |      2.606x |   83.019x |     16.936x |  1.187x |      1.814x |      2.374x |          unavailable |
| binary_trees    |   0.162x | 1.000x |      0.139x |    5.339x |      9.120x |  1.029x |      0.042x |      0.201x |          unavailable |
| collatz         |   0.682x | 1.000x |      1.680x |  107.071x |     10.880x |  1.334x |      3.385x |      4.379x |          unavailable |
| edigits         |  16.183x | 1.000x |    402.134x |   89.703x |    852.893x |  4.097x |      2.599x |     11.825x |          unavailable |
| factorial       |   0.003x | 1.000x |    128.544x |  179.625x |    749.705x |  4.928x |     12.176x |     20.144x |          unavailable |
| fannkuch        |  38.508x | 1.000x |      1.004x |   70.868x |    345.435x | 12.469x |      1.948x |     19.334x |          unavailable |
| fasta           |   6.145x | 1.000x |     80.868x |  143.617x |    861.926x |  5.104x |     48.976x |     30.760x |          unavailable |
| fft             |   1.470x | 1.000x |      2.167x |   85.507x |   1194.130x |  0.956x |      1.609x |      2.532x |          unavailable |
| fib             |   1.301x | 1.000x |      1.999x |   56.124x |    127.738x |  1.230x |      1.828x |      2.364x |          unavailable |
| huffman         |   8.630x | 1.000x |     20.215x |  103.857x |    263.659x | 50.601x |      7.719x |     12.920x |          unavailable |
| leibniz         |   1.192x | 1.000x |      2.707x |  150.279x |    101.861x |  7.460x |      3.562x |     13.640x |          unavailable |
| mandelbrot      |   1.205x | 1.000x |     12.159x |  109.789x |    127.635x |  1.162x |      2.188x |      1.974x |          unavailable |
| matmul          |  12.218x | 1.000x |      3.505x |   82.237x |    846.826x |  5.395x |      2.123x |      7.055x |          unavailable |
| merkletrees     |   1.532x | 1.000x |      6.653x |  806.736x |    633.069x | 31.381x |      8.420x |     44.143x |          unavailable |
| myers_diff      |   1.468x | 1.000x |      2.958x |   63.187x |    794.434x |  7.465x |      2.767x |      6.761x |          unavailable |
| nbody           |   2.471x | 1.000x |      2.580x |  212.493x |    309.842x |  7.153x |      3.059x |     46.414x |          unavailable |
| nqueen          |   1.170x | 1.000x |      1.507x |   83.985x |     97.827x | 56.585x |      2.017x |      1.287x |          unavailable |
| nsieve          |  22.290x | 1.000x |      2.803x |  111.005x |   1438.965x |  1.257x |      2.161x |      6.375x |          unavailable |
| pisum           |   0.754x | 1.000x |      1.906x |  101.806x |    541.507x |  5.309x |      2.014x |      8.094x |          unavailable |
| primes          |   0.789x | 1.000x |      3.127x |   64.037x |    568.809x |  1.215x |      6.451x |     21.574x |          unavailable |
| quicksort       |   5.447x | 1.000x |      2.030x |   17.604x |    107.163x |  3.004x |      7.012x |      2.577x |          unavailable |
| raytracer       |   3.923x | 1.000x |      3.015x |  445.178x |    345.086x |  2.862x |      6.345x |     76.166x |          unavailable |
| regex_lite      |   0.796x | 1.000x |      2.101x |  136.063x |   1285.928x |  1.155x |      1.665x |      2.162x |          unavailable |
| spectral_norm   |   5.744x | 1.000x |      2.006x |  152.458x |    188.158x |  7.735x |      4.634x |     22.608x |          unavailable |
| string_equality |   0.793x | 1.000x |    132.314x |   44.611x |    369.152x |  4.623x |      2.025x |      4.043x |          unavailable |
| sum_to_n        |   0.200x | 1.000x |     41.309x | 3557.540x |   3405.113x | 16.053x |     36.050x |     36.207x |          unavailable |
| tak             |   0.123x | 1.000x |      1.102x |   27.790x |      7.270x |  0.920x |      1.276x |      1.770x |          unavailable |
| tinytemplate    |  83.327x | 1.000x |      5.217x |  157.492x |   1297.965x |  3.017x |      3.033x |      6.870x |          unavailable |
| warden          |   0.963x | 1.000x |      2.687x |  212.215x |   1934.235x |  0.912x |      2.354x |      2.127x |          unavailable |
| astar           |   6.680x | 1.000x | unavailable |   34.557x | unavailable |  8.233x | unavailable | unavailable |          unavailable |
| base64_decode   |   5.119x | 1.000x | unavailable |   99.471x | unavailable |  3.376x | unavailable | unavailable |          unavailable |
| base64_encode   |   4.191x | 1.000x | unavailable |  106.322x | unavailable |  4.070x | unavailable | unavailable |          unavailable |
| constant_fold   |   0.248x | 1.000x | unavailable |    6.002x | unavailable |  0.358x | unavailable | unavailable |          unavailable |
| deriv           |   0.402x | 1.000x | unavailable |   16.029x | unavailable |  1.056x | unavailable | unavailable |          unavailable |
| dissimilar      |   5.800x | 1.000x | unavailable |   77.755x | unavailable |  5.067x | unavailable | unavailable |          unavailable |
| jql             |   1.168x | 1.000x | unavailable |    5.584x | unavailable |  0.638x | unavailable | unavailable |          unavailable |
| json_decode     |  41.637x | 1.000x | unavailable |  243.883x | unavailable |  1.941x | unavailable | unavailable |          unavailable |
| lru             |  26.850x | 1.000x | unavailable |   16.739x | unavailable |  7.692x | unavailable | unavailable |          unavailable |
| pulldown_cmark  |  13.180x | 1.000x | unavailable |   51.601x | unavailable |  2.660x | unavailable | unavailable |          unavailable |
| words_trie      |  14.178x | 1.000x | unavailable |   46.500x | unavailable | 11.854x | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              9.288x |         77,826,836 |          4/4 | unaudited  |
| Rust                 |              1.000x |         15,702,210 |          4/4 | unaudited  |
| Haskell              |         unavailable |        unavailable |          1/4 | incomplete |
| Python               |             43.341x |        325,532,327 |          4/4 | unaudited  |
| Node                 |         unavailable |        unavailable |          1/4 | incomplete |
| Roc                  |              2.257x |         20,475,284 |          4/4 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |          1/4 | incomplete |
| Koka                 |         unavailable |        unavailable |          1/4 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |          0/4 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.850x |        312,905,430 |        10/10 | audited    |
| Rust                 |              1.000x |         36,591,531 |        10/10 | audited    |
| Haskell              |         unavailable |        unavailable |         6/10 | incomplete |
| Python               |             64.064x |      2,664,190,125 |        10/10 | unaudited  |
| Node                 |         unavailable |        unavailable |         6/10 | incomplete |
| Roc                  |              3.520x |        256,616,012 |        10/10 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         6/10 | incomplete |
| Koka                 |         unavailable |        unavailable |         6/10 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/10 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              3.137x |        221,025,088 |        14/14 | audited    |
| Rust                 |              1.000x |        143,519,315 |        14/14 | audited    |
| Haskell              |         unavailable |        unavailable |        13/14 | incomplete |
| Python               |             75.450x |      7,077,696,896 |        14/14 | unaudited  |
| Node                 |         unavailable |        unavailable |        13/14 | incomplete |
| Roc                  |              4.324x |        653,926,166 |        14/14 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        13/14 | incomplete |
| Koka                 |         unavailable |        unavailable |        13/14 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/14 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              0.797x |        267,470,426 |        12/12 | unaudited  |
| Rust                 |              1.000x |        582,277,076 |        12/12 | unaudited  |
| Haskell              |         unavailable |        unavailable |         9/12 | incomplete |
| Python               |            125.724x |     30,431,690,724 |        12/12 | unaudited  |
| Node                 |         unavailable |        unavailable |         9/12 | incomplete |
| Roc                  |              3.067x |        706,823,458 |        12/12 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         9/12 | incomplete |
| Koka                 |         unavailable |        unavailable |         9/12 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/12 | incomplete |

### All 40 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.263x |        879,227,780 |        40/40 | unaudited  |
| Rust                 |              1.000x |        778,090,132 |        40/40 | unaudited  |
| Haskell              |         unavailable |        unavailable |        29/40 | incomplete |
| Python               |             79.864x |     40,499,110,072 |        40/40 | unaudited  |
| Node                 |         unavailable |        unavailable |        29/40 | incomplete |
| Roc                  |              3.472x |      1,637,840,920 |        40/40 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        29/40 | incomplete |
| Koka                 |         unavailable |        unavailable |        29/40 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/40 | incomplete |
