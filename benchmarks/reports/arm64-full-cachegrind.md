# arm64-full-cachegrind comparison

Architecture: `arm64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `e835aa25d0cfa32437621b9883902c1bc9e751c57faca8334aac9981e047cea4`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Every workload counts toward Dark regressions. Only audited pairs enter the Rust geometric mean.

| Suite                  | Workloads | Rust pairs | Darklang / Rust | Included programs                                                                                                                                         |
| ---------------------- | --------: | ---------: | --------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |         7 |          0 |     unavailable |                                                                                                                                                           |
| Application components |        10 |         10 |          2.659x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                        |
| Benchmark games        |        14 |         13 |          2.397x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `primes`, `quicksort`, `spectral_norm`, `deriv` |
| Microbenchmarks        |        12 |          9 |          0.345x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                      |

## Stored versions and coverage

| Language             | Version / compiler commit                                                          | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags       |
| -------------------- | ---------------------------------------------------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------------- |
| Darklang             | 3aea8ca8944e20bb37133a71ed0a02b11cccefe5                                           | 2027-01-01T17:06:17+00:00        | 43/43        | 32/43                | not recorded                                             | not recorded        |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)                                               | 2027-01-01T15:05:36.450217+00:00 | 43/43        | 32/43                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded        |
| Haskell              | The Glorious Glasgow Haskell Compilation System, version 9.10.3                    | 2026-09-30T23:16:41.656847+00:00 | 29/43        | 0/29                 | -O2, -j1, -fno-full-laziness                             | not recorded        |
| Python               | Python 3.14.4                                                                      | 2027-01-01T15:10:31.963269+00:00 | 43/43        | 0/43                 | not recorded                                             | not recorded        |
| Node                 | v26.10.0                                                                           | 2026-09-30T22:53:19.949001+00:00 | 29/43        | 0/29                 | not recorded                                             | --stack-size=400000 |
| Roc                  | roc nightly pre-release, built from commit d73ea10 on Tue Sep  9 09:05:23 UTC 2025 | 2027-01-01T15:05:56.605691+00:00 | 43/43        | 0/43                 | build, --optimize, --max-threads=1                       | not recorded        |
| OCaml 5              | 5.4.0                                                                              | 2026-09-30T23:16:31.761763+00:00 | 29/43        | 0/29                 | -O3                                                      | not recorded        |
| Koka                 | Koka 3.2.9, 05:27:12 Sep 18 2026 (ghc release version)                             | 2026-09-30T23:07:50.973016+00:00 | 29/43        | 0/29                 | -O2, --compile, --target=c, --jobs=1                     | not recorded        |
| Darklang interpreter | Darklang CLI alpha-0b3888d (unable to check for updates)                           | 2026-09-30T23:50:09.003682+00:00 | 0/43         | 0/0                  | not recorded                                             | not recorded        |

Haskell provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Roc provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Koka provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Darklang interpreter provenance: Shared Dark sources adapted for interpreter CLI arguments and compatibility syntax; private prepared rundir per workload.

Audited means the implementation's algorithm and source have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |    Darklang |        Rust |                Haskell |         Python |                   Node |         Roc |                OCaml 5 |                   Koka |           Darklang interpreter |
| --------------- | ----------: | ----------: | ---------------------: | -------------: | ---------------------: | ----------: | ---------------------: | ---------------------: | -----------------------------: |
| ackermann       | 122,785,998 |  89,563,377 |            233,400,994 |  7,435,472,257 |          1,516,835,463 | 106,274,620 |            162,424,125 |            212,597,040 | 289,145,313,294 (stale source) |
| binary_trees    |  10,324,326 |  63,866,976 |              8,898,851 |    340,995,307 |            582,470,517 |  65,692,346 |              2,707,513 |             12,819,368 |   5,814,696,606 (stale source) |
| collatz         |  52,265,252 |  76,638,059 |            128,727,727 |  8,205,649,955 |            833,796,066 | 102,248,660 |            259,426,181 |            335,589,458 | 425,260,861,507 (stale source) |
| edigits         |  10,388,346 |     659,521 |            265,141,921 |     59,147,423 |            562,343,833 |   2,701,430 |              1,713,357 |              7,796,510 |   1,522,774,854 (stale source) |
| factorial       |       3,205 |     974,906 |            125,292,326 |    175,030,586 |            730,737,936 |   4,803,076 |             11,868,178 |             19,634,045 |   5,357,225,486 (stale source) |
| fannkuch        |  65,096,991 |   1,712,059 |              1,718,122 |    121,270,936 |            591,338,572 |  21,344,605 |              3,335,411 |             33,097,145 |   6,033,536,974 (stale source) |
| fasta           |   3,472,151 |     707,703 |             57,213,413 |    101,594,714 |            609,808,280 |   3,610,919 |             34,650,553 |             21,762,398 |   6,014,617,633 (stale source) |
| fft             |     658,641 |     449,261 |                973,158 |     38,345,159 |            536,253,760 |     429,190 |                722,584 |              1,137,083 |     278,252,826 (stale source) |
| fib             |   7,628,986 |   5,862,695 |             11,719,410 |    329,006,937 |            748,863,281 |   7,210,589 |             10,714,525 |             13,857,117 |  14,454,720,917 (stale source) |
| huffman         |  20,910,659 |   2,568,318 |             51,915,841 |    268,527,848 |            677,109,249 | 129,949,191 |             19,822,679 |             33,179,408 |   8,317,129,570 (stale source) |
| leibniz         |  17,001,885 |  14,261,215 |             38,600,186 |  2,143,113,467 |          1,452,648,330 | 106,382,059 |             50,795,138 |            194,513,856 | 147,544,535,529 (stale source) |
| mandelbrot      |  15,140,221 |  12,564,115 |            152,762,299 |  1,379,389,590 |          1,603,591,927 |  14,596,509 |             27,494,555 |             24,805,233 |  75,903,469,772 (stale source) |
| matmul          |   3,586,907 |     653,990 |              2,291,323 |     53,762,272 |            553,659,724 |   3,527,431 |              1,387,961 |              4,612,594 |   2,849,175,849 (stale source) |
| merkletrees     |   3,869,184 |   2,525,837 |             16,803,531 |  2,037,518,594 |          1,598,893,490 |  79,255,410 |             21,266,422 |            111,489,582 |  46,987,635,452 (stale source) |
| myers_diff      |     949,347 |     681,748 |              2,015,809 |     43,077,787 |            541,452,321 |   5,087,472 |              1,886,025 |              4,607,829 |  49,678,067,699 (stale source) |
| nbody           |  10,352,624 |   4,206,429 |             10,853,927 |    893,793,492 |          1,303,265,830 |  30,086,536 |             12,867,536 |            195,226,396 |  24,304,253,249 (stale source) |
| nqueen          |   6,923,924 |   5,917,522 |              8,914,559 |    496,982,107 |            578,875,108 | 334,831,590 |             11,932,641 |              7,613,051 |  18,125,344,494 (stale source) |
| nsieve          |   7,054,191 |     372,725 |              1,044,317 |     41,338,096 |            536,073,290 |     468,192 |                805,016 |              2,374,896 |   1,356,945,184 (stale source) |
| pisum           |     803,272 |   1,065,116 |              2,029,711 |    108,385,393 |            576,664,517 |   5,653,154 |              2,145,234 |              8,619,235 |   4,600,202,460 (stale source) |
| primes          |   1,074,218 |   1,362,564 |              4,260,329 |     87,242,146 |            774,931,671 |   1,654,951 |              8,788,415 |             29,391,711 |   4,415,323,348 (stale source) |
| quicksort       |  22,442,574 |   5,976,598 |             12,134,973 |    105,223,117 |            640,449,577 |  17,955,322 |             41,908,136 |             15,403,032 |   3,248,091,566 (stale source) |
| raytracer       |  14,621,185 |   4,072,031 |             12,276,041 |  1,810,724,862 |          1,405,135,093 |  11,652,779 |             25,835,658 |            310,136,778 |  32,144,683,021 (stale source) |
| regex_lite      |     325,402 |     413,272 |                867,990 |     56,137,163 |            531,166,575 |     476,937 |                687,752 |                893,174 |     382,682,381 (stale source) |
| spectral_norm   |  26,105,532 |   4,913,122 |              9,857,137 |    749,007,515 |            924,402,353 |  38,000,381 |             22,764,705 |            111,068,677 |  49,626,407,032 (stale source) |
| string_equality |   1,167,670 |   1,472,193 |            194,765,556 |     66,201,526 |            543,387,761 |   6,804,929 |              2,981,067 |              5,951,367 |     769,239,043 (stale source) |
| sum_to_n        |      52,828 |     265,028 |             10,940,691 |    942,189,626 |            901,837,453 |   4,251,577 |              9,547,733 |              9,589,288 |  26,390,505,010 (stale source) |
| tak             |  48,001,332 | 391,113,996 |            431,125,109 | 10,869,027,188 |          2,843,356,975 | 359,864,342 |            499,215,239 |            692,436,379 | 474,568,017,657 (stale source) |
| tinytemplate    |  24,692,197 |     415,155 |              2,164,752 |     65,515,567 |            538,603,746 |   1,252,023 |              1,258,729 |              2,850,619 |   5,677,129,280 (stale source) |
| warden          |     241,269 |     274,539 |                737,195 |     58,140,535 |            530,637,964 |     250,122 |                645,878 |                583,637 |     292,693,946 (stale source) |
| astar           |  11,423,119 |   1,778,731 | missing implementation |     61,446,142 | missing implementation |  14,643,063 | missing implementation | missing implementation |                   not measured |
| base64_decode   |   1,726,085 |     371,032 | missing implementation |     36,919,152 | missing implementation |   1,252,039 | missing implementation | missing implementation |                   not measured |
| base64_encode   |   1,389,967 |     345,606 | missing implementation |     36,728,259 | missing implementation |   1,405,859 | missing implementation | missing implementation |                   not measured |
| constant_fold   |   3,930,090 |  15,892,663 | missing implementation |     95,416,419 | missing implementation |   5,686,388 | missing implementation | missing implementation |                   not measured |
| deriv           |  15,063,492 |  38,082,893 | missing implementation |    610,405,731 | missing implementation |  40,199,509 | missing implementation | missing implementation |                   not measured |
| dissimilar      |   7,363,229 |   1,425,030 | missing implementation |    110,731,155 | missing implementation |   7,219,867 | missing implementation | missing implementation |                   not measured |
| jql             |  12,686,140 |  12,298,421 | missing implementation |     68,620,577 | missing implementation |   7,842,482 | missing implementation | missing implementation |                   not measured |
| json_decode     |  14,246,145 |     346,359 | missing implementation |     84,639,497 | missing implementation |     671,963 | missing implementation | missing implementation |                   not measured |
| lru             | 164,562,185 |   8,550,431 | missing implementation |    141,687,598 | missing implementation |  65,772,120 | missing implementation | missing implementation |                   not measured |
| pulldown_cmark  |  16,079,501 |   1,564,461 | missing implementation |     80,907,840 | missing implementation |   4,160,745 | missing implementation | missing implementation |                   not measured |
| words_trie      |  26,804,369 |   1,912,509 | missing implementation |     94,287,678 | missing implementation |  22,668,157 | missing implementation | missing implementation |                   not measured |
| search_engine   |  54,704,495 |   5,736,736 | missing implementation |     67,684,352 | missing implementation |  12,973,541 | missing implementation | missing implementation |                   not measured |
| csv_analytics   | 111,604,427 |   5,803,033 | missing implementation |     63,378,925 | missing implementation |  13,735,744 | missing implementation | missing implementation |                   not measured |
| css_minify      |  34,739,830 |   6,065,043 | missing implementation |     97,349,219 | missing implementation |  16,216,250 | missing implementation | missing implementation |                   not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |    Python |        Node |     Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | --------: | ----------: | ------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.371x | 1.000x |      2.606x |   83.019x |     16.936x |  1.187x |      1.814x |      2.374x |          unavailable |
| binary_trees    |   0.162x | 1.000x |      0.139x |    5.339x |      9.120x |  1.029x |      0.042x |      0.201x |          unavailable |
| collatz         |   0.682x | 1.000x |      1.680x |  107.070x |     10.880x |  1.334x |      3.385x |      4.379x |          unavailable |
| edigits         |  15.751x | 1.000x |    402.022x |   89.682x |    852.655x |  4.096x |      2.598x |     11.821x |          unavailable |
| factorial       |   0.003x | 1.000x |    128.517x |  179.536x |    749.547x |  4.927x |     12.174x |     20.139x |          unavailable |
| fannkuch        |  38.023x | 1.000x |      1.004x |   70.833x |    345.396x | 12.467x |      1.948x |     19.332x |          unavailable |
| fasta           |   4.906x | 1.000x |     80.844x |  143.556x |    861.673x |  5.102x |     48.962x |     30.751x |          unavailable |
| fft             |   1.466x | 1.000x |      2.166x |   85.352x |   1193.635x |  0.955x |      1.608x |      2.531x |          unavailable |
| fib             |   1.301x | 1.000x |      1.999x |   56.119x |    127.734x |  1.230x |      1.828x |      2.364x |          unavailable |
| huffman         |   8.142x | 1.000x |     20.214x |  104.554x |    263.639x | 50.597x |      7.718x |     12.919x |          unavailable |
| leibniz         |   1.192x | 1.000x |      2.707x |  150.276x |    101.860x |  7.460x |      3.562x |     13.639x |          unavailable |
| mandelbrot      |   1.205x | 1.000x |     12.159x |  109.788x |    127.633x |  1.162x |      2.188x |      1.974x |          unavailable |
| matmul          |   5.485x | 1.000x |      3.504x |   82.207x |    846.587x |  5.394x |      2.122x |      7.053x |          unavailable |
| merkletrees     |   1.532x | 1.000x |      6.653x |  806.671x |    633.015x | 31.378x |      8.420x |     44.140x |          unavailable |
| myers_diff      |   1.393x | 1.000x |      2.957x |   63.187x |    794.212x |  7.462x |      2.766x |      6.759x |          unavailable |
| nbody           |   2.461x | 1.000x |      2.580x |  212.483x |    309.827x |  7.153x |      3.059x |     46.411x |          unavailable |
| nqueen          |   1.170x | 1.000x |      1.506x |   83.985x |     97.824x | 56.583x |      2.016x |      1.287x |          unavailable |
| nsieve          |  18.926x | 1.000x |      2.802x |  110.908x |   1438.254x |  1.256x |      2.160x |      6.372x |          unavailable |
| pisum           |   0.754x | 1.000x |      1.906x |  101.759x |    541.410x |  5.308x |      2.014x |      8.092x |          unavailable |
| primes          |   0.788x | 1.000x |      3.127x |   64.028x |    568.730x |  1.215x |      6.450x |     21.571x |          unavailable |
| quicksort       |   3.755x | 1.000x |      2.030x |   17.606x |    107.160x |  3.004x |      7.012x |      2.577x |          unavailable |
| raytracer       |   3.591x | 1.000x |      3.015x |  444.674x |    345.070x |  2.862x |      6.345x |     76.163x |          unavailable |
| regex_lite      |   0.787x | 1.000x |      2.100x |  135.836x |   1285.271x |  1.154x |      1.664x |      2.161x |          unavailable |
| spectral_norm   |   5.313x | 1.000x |      2.006x |  152.450x |    188.150x |  7.734x |      4.633x |     22.607x |          unavailable |
| string_equality |   0.793x | 1.000x |    132.296x |   44.968x |    369.101x |  4.622x |      2.025x |      4.043x |          unavailable |
| sum_to_n        |   0.199x | 1.000x |     41.281x | 3555.057x |   3402.801x | 16.042x |     36.025x |     36.182x |          unavailable |
| tak             |   0.123x | 1.000x |      1.102x |   27.790x |      7.270x |  0.920x |      1.276x |      1.770x |          unavailable |
| tinytemplate    |  59.477x | 1.000x |      5.214x |  157.810x |   1297.356x |  3.016x |      3.032x |      6.866x |          unavailable |
| warden          |   0.879x | 1.000x |      2.685x |  211.775x |   1932.833x |  0.911x |      2.353x |      2.126x |          unavailable |
| astar           |   6.422x | 1.000x | unavailable |   34.545x | unavailable |  8.232x | unavailable | unavailable |          unavailable |
| base64_decode   |   4.652x | 1.000x | unavailable |   99.504x | unavailable |  3.374x | unavailable | unavailable |          unavailable |
| base64_encode   |   4.022x | 1.000x | unavailable |  106.272x | unavailable |  4.068x | unavailable | unavailable |          unavailable |
| constant_fold   |   0.247x | 1.000x | unavailable |    6.004x | unavailable |  0.358x | unavailable | unavailable |          unavailable |
| deriv           |   0.396x | 1.000x | unavailable |   16.028x | unavailable |  1.056x | unavailable | unavailable |          unavailable |
| dissimilar      |   5.167x | 1.000x | unavailable |   77.704x | unavailable |  5.066x | unavailable | unavailable |          unavailable |
| jql             |   1.032x | 1.000x | unavailable |    5.580x | unavailable |  0.638x | unavailable | unavailable |          unavailable |
| json_decode     |  41.131x | 1.000x | unavailable |  244.369x | unavailable |  1.940x | unavailable | unavailable |          unavailable |
| lru             |  19.246x | 1.000x | unavailable |   16.571x | unavailable |  7.692x | unavailable | unavailable |          unavailable |
| pulldown_cmark  |  10.278x | 1.000x | unavailable |   51.716x | unavailable |  2.660x | unavailable | unavailable |          unavailable |
| words_trie      |  14.015x | 1.000x | unavailable |   49.301x | unavailable | 11.853x | unavailable | unavailable |          unavailable |
| search_engine   |   9.536x | 1.000x | unavailable |   11.798x | unavailable |  2.261x | unavailable | unavailable |          unavailable |
| csv_analytics   |  19.232x | 1.000x | unavailable |   10.922x | unavailable |  2.367x | unavailable | unavailable |          unavailable |
| css_minify      |   5.728x | 1.000x | unavailable |   16.051x | unavailable |  2.674x | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              8.580x |        261,869,819 |          7/7 | unaudited  |
| Rust                 |              1.000x |         33,307,879 |          7/7 | unaudited  |
| Haskell              |         unavailable |        unavailable |          1/7 | incomplete |
| Python               |             25.657x |        554,187,635 |          7/7 | unaudited  |
| Node                 |         unavailable |        unavailable |          1/7 | incomplete |
| Roc                  |              2.328x |         63,400,652 |          7/7 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |          1/7 | incomplete |
| Koka                 |         unavailable |        unavailable |          1/7 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |          0/7 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.659x |        244,426,266 |        10/10 | audited    |
| Rust                 |              1.000x |         36,593,503 |        10/10 | audited    |
| Haskell              |         unavailable |        unavailable |         6/10 | incomplete |
| Python               |             64.374x |      2,667,791,191 |        10/10 | unaudited  |
| Node                 |         unavailable |        unavailable |         6/10 | incomplete |
| Roc                  |              3.519x |        256,615,419 |        10/10 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         6/10 | incomplete |
| Koka                 |         unavailable |        unavailable |         6/10 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/10 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.778x |        200,894,681 |        14/14 | unaudited  |
| Rust                 |              1.000x |        143,522,054 |        14/14 | unaudited  |
| Haskell              |         unavailable |        unavailable |        13/14 | incomplete |
| Python               |             75.436x |      7,077,671,040 |        14/14 | unaudited  |
| Node                 |         unavailable |        unavailable |        13/14 | incomplete |
| Roc                  |              4.324x |        653,925,131 |        14/14 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        13/14 | incomplete |
| Koka                 |         unavailable |        unavailable |        13/14 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/14 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              0.784x |        267,072,625 |        12/12 | unaudited  |
| Rust                 |              1.000x |        582,279,582 |        12/12 | unaudited  |
| Haskell              |         unavailable |        unavailable |         9/12 | incomplete |
| Python               |            125.808x |     30,432,363,843 |        12/12 | unaudited  |
| Node                 |         unavailable |        unavailable |         9/12 | incomplete |
| Roc                  |              3.066x |        706,822,867 |        12/12 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         9/12 | incomplete |
| Koka                 |         unavailable |        unavailable |         9/12 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/12 | incomplete |

### All 43 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.321x |        974,263,391 |        43/43 | unaudited  |
| Rust                 |              1.000x |        795,703,018 |        43/43 | unaudited  |
| Haskell              |         unavailable |        unavailable |        29/43 | incomplete |
| Python               |             70.357x |     40,732,013,709 |        43/43 | unaudited  |
| Node                 |         unavailable |        unavailable |        29/43 | incomplete |
| Roc                  |              3.386x |      1,680,764,069 |        43/43 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        29/43 | incomplete |
| Koka                 |         unavailable |        unavailable |        29/43 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/43 | incomplete |
