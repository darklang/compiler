# arm64-full-cachegrind comparison

Architecture: `arm64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `4635e1340878d76e8625ddea643585651f10892e3c57fcb7c05ce159852ac545`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Applications are the primary comparison. Each row uses the geometric mean of audited ratios.

| Suite                  | Workloads | Darklang / Rust | Included programs                                                                                                                                          |
| ---------------------- | --------: | --------------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |         1 |         83.794x | `tinytemplate`                                                                                                                                             |
| Application components |         6 |          1.999x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`                                                                                        |
| Benchmark games        |        13 |          3.748x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm` |
| Microbenchmarks        |         9 |          0.344x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`                                                       |

## Stored versions and coverage

| Language             | Version / compiler commit                                                          | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags       |
| -------------------- | ---------------------------------------------------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------------- |
| Darklang             | 165c64b3026d0ec23b09bd4274d24fe2642a2542                                           | 2026-12-31T21:40:01+00:00        | 29/29        | 29/29                | not recorded                                             | not recorded        |
| Rust                 | rustc 1.98.0 (88d9e12ae 2026-08-18)                                                | 2026-09-30T22:49:24.673286+00:00 | 29/29        | 29/29                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded        |
| Haskell              | The Glorious Glasgow Haskell Compilation System, version 9.10.3                    | 2026-09-30T23:16:41.656847+00:00 | 29/29        | 0/29                 | -O2, -j1, -fno-full-laziness                             | not recorded        |
| Python               | Python 3.14.4                                                                      | 2026-09-30T22:51:43.939609+00:00 | 29/29        | 0/29                 | not recorded                                             | not recorded        |
| Node                 | v26.10.0                                                                           | 2026-09-30T22:53:19.949001+00:00 | 29/29        | 0/29                 | not recorded                                             | --stack-size=400000 |
| Roc                  | roc nightly pre-release, built from commit d73ea10 on Tue Sep  9 09:05:23 UTC 2025 | 2026-09-30T22:50:17.952015+00:00 | 29/29        | 0/29                 | build, --optimize, --max-threads=1                       | not recorded        |
| OCaml 5              | 5.4.0                                                                              | 2026-09-30T23:16:31.761763+00:00 | 29/29        | 0/29                 | -O3                                                      | not recorded        |
| Koka                 | Koka 3.2.9, 05:27:12 Sep 18 2026 (ghc release version)                             | 2026-09-30T23:07:50.973016+00:00 | 29/29        | 0/29                 | -O2, --compile, --target=c, --jobs=1                     | not recorded        |
| Darklang interpreter | Darklang CLI alpha-0b3888d (unable to check for updates)                           | 2026-09-30T23:50:09.003682+00:00 | 0/29         | 0/0                  | not recorded                                             | not recorded        |

Haskell provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Roc provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Koka provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Darklang interpreter provenance: Shared Dark sources adapted for interpreter CLI arguments and compatibility syntax; private prepared rundir per workload.

Audited means the implementation's algorithm and source have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |    Darklang |        Rust |     Haskell |         Python |          Node |         Roc |     OCaml 5 |        Koka |           Darklang interpreter |
| --------------- | ----------: | ----------: | ----------: | -------------: | ------------: | ----------: | ----------: | ----------: | -----------------------------: |
| ackermann       | 122,786,112 |  89,563,151 | 233,400,994 |  7,435,668,667 | 1,516,835,463 | 106,273,515 | 162,424,125 | 212,597,040 | 289,145,313,294 (stale source) |
| binary_trees    |  10,324,456 |  63,997,960 |   8,898,851 |    341,105,822 |   582,470,517 |  65,691,242 |   2,707,513 |  12,819,368 |   5,814,696,606 (stale source) |
| collatz         |  52,265,349 |  76,740,243 | 128,727,727 |  8,205,848,631 |   833,796,066 | 102,247,557 | 259,426,181 | 335,589,458 | 425,260,861,507 (stale source) |
| edigits         |  11,317,332 |     690,554 | 265,141,921 |     59,378,989 |   562,343,833 |   2,700,297 |   1,713,357 |   7,796,510 |   1,522,774,854 (stale source) |
| factorial       |       3,359 |     974,735 | 125,292,326 |    175,304,082 |   730,737,936 |   4,801,889 |  11,868,178 |  19,634,045 |   5,357,225,486 (stale source) |
| fannkuch        |  72,158,974 |   1,718,504 |   1,718,122 |    121,496,519 |   591,338,572 |  21,343,464 |   3,335,411 |  33,097,145 |   6,033,536,974 (stale source) |
| fasta           |   4,350,438 |     702,823 |  57,213,413 |    101,857,934 |   609,808,280 |   3,609,682 |  34,650,553 |  21,762,398 |   6,014,617,633 (stale source) |
| fft             |     673,274 |     450,077 |     973,158 |     38,591,395 |   536,253,760 |     428,098 |     722,584 |   1,137,083 |     278,252,826 (stale source) |
| fib             |   7,629,051 |   5,862,444 |  11,719,410 |    329,222,938 |   748,863,281 |   7,209,452 |  10,714,525 |  13,857,117 |  14,454,720,917 (stale source) |
| huffman         |  23,520,128 |   2,654,580 |  51,915,841 |    268,278,666 |   677,109,249 | 129,947,983 |  19,822,679 |  33,179,408 |   8,317,129,570 (stale source) |
| leibniz         |  17,001,990 |  14,263,392 |  38,600,186 |  2,143,353,715 | 1,452,648,330 | 106,380,826 |  50,795,138 | 194,513,856 | 147,544,535,529 (stale source) |
| mandelbrot      |  15,140,359 |  12,561,627 | 152,762,299 |  1,379,594,763 | 1,603,591,927 |  14,595,366 |  27,494,555 |  24,805,233 |  75,903,469,772 (stale source) |
| matmul          |   8,217,690 |     649,218 |   2,291,323 |     53,970,927 |   553,659,724 |   3,526,241 |   1,387,961 |   4,612,594 |   2,849,175,849 (stale source) |
| merkletrees     |   3,869,306 |   2,525,594 |  16,803,531 |  2,037,712,038 | 1,598,893,490 |  79,254,154 |  21,266,422 | 111,489,582 |  46,987,635,452 (stale source) |
| myers_diff      |   1,014,713 |     680,030 |   2,015,809 |     43,307,251 |   541,452,321 |   5,086,274 |   1,886,025 |   4,607,829 |  49,678,067,699 (stale source) |
| nbody           |  10,392,721 |   4,253,933 |  10,853,927 |    893,988,107 | 1,303,265,830 |  30,085,462 |  12,867,536 | 195,226,396 |  24,304,253,249 (stale source) |
| nqueen          |   6,923,989 |   5,917,279 |   8,914,559 |    497,218,032 |   578,875,108 | 334,829,317 |  11,932,641 |   7,613,051 |  18,125,344,494 (stale source) |
| nsieve          |   8,627,773 |     384,875 |   1,044,317 |     41,579,651 |   536,073,290 |     467,068 |     805,016 |   2,374,896 |   1,356,945,184 (stale source) |
| pisum           |     803,426 |   1,164,875 |   2,029,711 |    108,606,163 |   576,664,517 |   5,651,904 |   2,145,234 |   8,619,235 |   4,600,202,460 (stale source) |
| primes          |   1,074,307 |   1,264,647 |   4,260,329 |     87,452,499 |   774,931,671 |   1,653,765 |   8,788,415 |  29,391,711 |   4,415,323,348 (stale source) |
| quicksort       |  34,489,577 |   6,083,846 |  12,134,973 |    105,361,021 |   640,449,577 |  17,954,163 |  41,908,136 |  15,403,032 |   3,248,091,566 (stale source) |
| raytracer       |  15,975,244 |   4,071,804 |  12,276,041 |  1,813,642,936 | 1,405,135,093 |  11,651,665 |  25,835,658 | 310,136,778 |  32,144,683,021 (stale source) |
| regex_lite      |     344,847 |     417,286 |     867,990 |     56,322,827 |   531,166,575 |     475,699 |     687,752 |     893,174 |     382,682,381 (stale source) |
| spectral_norm   |  28,574,080 |   4,910,505 |   9,857,137 |    749,241,105 |   924,402,353 |  37,999,116 |  22,764,705 | 111,068,677 |  49,626,407,032 (stale source) |
| string_equality |   1,167,998 |   1,481,761 | 194,765,556 |     66,991,847 |   543,387,761 |   6,803,761 |   2,981,067 |   5,951,367 |     769,239,043 (stale source) |
| sum_to_n        |      52,990 |     264,794 |  10,940,691 |    942,413,274 |   901,837,453 |   4,250,461 |   9,547,733 |   9,589,288 |  26,390,505,010 (stale source) |
| tak             |  48,001,584 | 391,113,710 | 431,125,109 | 10,869,237,783 | 2,843,356,975 | 359,863,181 | 499,215,239 | 692,436,379 | 474,568,017,657 (stale source) |
| tinytemplate    |  35,314,114 |     421,440 |   2,164,752 |     65,544,848 |   538,603,746 |   1,250,860 |   1,258,729 |   2,850,619 |   5,677,129,280 (stale source) |
| warden          |     273,496 |     274,791 |     737,195 |     58,390,299 |   530,637,964 |     248,878 |     645,878 |     583,637 |     292,693,946 (stale source) |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |  Haskell |    Python |      Node |     Roc | OCaml 5 |    Koka | Darklang interpreter |
| --------------- | -------: | -----: | -------: | --------: | --------: | ------: | ------: | ------: | -------------------: |
| ackermann       |   1.371x | 1.000x |   2.606x |   83.022x |   16.936x |  1.187x |  1.814x |  2.374x |          unavailable |
| binary_trees    |   0.161x | 1.000x |   0.139x |    5.330x |    9.101x |  1.026x |  0.042x |  0.200x |          unavailable |
| collatz         |   0.681x | 1.000x |   1.677x |  106.930x |   10.865x |  1.332x |  3.381x |  4.373x |          unavailable |
| edigits         |  16.389x | 1.000x | 383.955x |   85.987x |  814.337x |  3.910x |  2.481x | 11.290x |          unavailable |
| factorial       |   0.003x | 1.000x | 128.540x |  179.848x |  749.679x |  4.926x | 12.176x | 20.143x |          unavailable |
| fannkuch        |  41.989x | 1.000x |   1.000x |   70.699x |  344.101x | 12.420x |  1.941x | 19.259x |          unavailable |
| fasta           |   6.190x | 1.000x |  81.405x |  144.927x |  867.656x |  5.136x | 49.302x | 30.964x |          unavailable |
| fft             |   1.496x | 1.000x |   2.162x |   85.744x | 1191.471x |  0.951x |  1.605x |  2.526x |          unavailable |
| fib             |   1.301x | 1.000x |   1.999x |   56.158x |  127.739x |  1.230x |  1.828x |  2.364x |          unavailable |
| huffman         |   8.860x | 1.000x |  19.557x |  101.063x |  255.072x | 48.952x |  7.467x | 12.499x |          unavailable |
| leibniz         |   1.192x | 1.000x |   2.706x |  150.270x |  101.845x |  7.458x |  3.561x | 13.637x |          unavailable |
| mandelbrot      |   1.205x | 1.000x |  12.161x |  109.826x |  127.658x |  1.162x |  2.189x |  1.975x |          unavailable |
| matmul          |  12.658x | 1.000x |   3.529x |   83.132x |  852.810x |  5.432x |  2.138x |  7.105x |          unavailable |
| merkletrees     |   1.532x | 1.000x |   6.653x |  806.825x |  633.076x | 31.380x |  8.420x | 44.144x |          unavailable |
| myers_diff      |   1.492x | 1.000x |   2.964x |   63.684x |  796.218x |  7.479x |  2.773x |  6.776x |          unavailable |
| nbody           |   2.443x | 1.000x |   2.552x |  210.156x |  306.367x |  7.072x |  3.025x | 45.893x |          unavailable |
| nqueen          |   1.170x | 1.000x |   1.507x |   84.028x |   97.828x | 56.585x |  2.017x |  1.287x |          unavailable |
| nsieve          |  22.417x | 1.000x |   2.713x |  108.034x | 1392.850x |  1.214x |  2.092x |  6.171x |          unavailable |
| pisum           |   0.690x | 1.000x |   1.742x |   93.234x |  495.044x |  4.852x |  1.842x |  7.399x |          unavailable |
| primes          |   0.849x | 1.000x |   3.369x |   69.152x |  612.765x |  1.308x |  6.949x | 23.241x |          unavailable |
| quicksort       |   5.669x | 1.000x |   1.995x |   17.318x |  105.271x |  2.951x |  6.888x |  2.532x |          unavailable |
| raytracer       |   3.923x | 1.000x |   3.015x |  445.415x |  345.089x |  2.862x |  6.345x | 76.167x |          unavailable |
| regex_lite      |   0.826x | 1.000x |   2.080x |  134.974x | 1272.908x |  1.140x |  1.648x |  2.140x |          unavailable |
| spectral_norm   |   5.819x | 1.000x |   2.007x |  152.579x |  188.250x |  7.738x |  4.636x | 22.619x |          unavailable |
| string_equality |   0.788x | 1.000x | 131.442x |   45.211x |  366.718x |  4.592x |  2.012x |  4.016x |          unavailable |
| sum_to_n        |   0.200x | 1.000x |  41.318x | 3559.043x | 3405.808x | 16.052x | 36.057x | 36.214x |          unavailable |
| tak             |   0.123x | 1.000x |   1.102x |   27.790x |    7.270x |  0.920x |  1.276x |  1.770x |          unavailable |
| tinytemplate    |  83.794x | 1.000x |   5.137x |  155.526x | 1278.008x |  2.968x |  2.987x |  6.764x |          unavailable |
| warden          |   0.995x | 1.000x |   2.683x |  212.490x | 1931.060x |  0.906x |  2.350x |  2.124x |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |             83.794x |         35,314,114 |          1/1 | audited    |
| Rust                 |              1.000x |            421,440 |          1/1 | audited    |
| Haskell              |              5.137x |          2,164,752 |          1/1 | unaudited  |
| Python               |            155.526x |         65,544,848 |          1/1 | unaudited  |
| Node                 |           1278.008x |        538,603,746 |          1/1 | unaudited  |
| Roc                  |              2.968x |          1,250,860 |          1/1 | unaudited  |
| OCaml 5              |              2.987x |          1,258,729 |          1/1 | unaudited  |
| Koka                 |              6.764x |          2,850,619 |          1/1 | unaudited  |
| Darklang interpreter |         unavailable |        unavailable |          0/1 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              1.999x |         41,801,702 |          6/6 | audited    |
| Rust                 |              1.000x |          8,548,568 |          6/6 | audited    |
| Haskell              |              3.581x |         68,786,034 |          6/6 | unaudited  |
| Python               |            138.472x |      2,278,533,374 |          6/6 | unaudited  |
| Node                 |            768.040x |      4,221,754,962 |          6/6 | unaudited  |
| Roc                  |              3.177x |        147,838,597 |          6/6 | unaudited  |
| OCaml 5              |              3.058x |         49,600,576 |          6/6 | unaudited  |
| Koka                 |              6.481x |        350,537,909 |          6/6 | unaudited  |
| Darklang interpreter |         unavailable |        unavailable |          0/6 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              3.748x |        215,461,002 |        13/13 | audited    |
| Rust                 |              1.000x |        105,661,365 |        13/13 | audited    |
| Haskell              |              4.305x |        551,894,702 |        13/13 | unaudited  |
| Python               |             84.983x |      6,469,957,407 |        13/13 | unaudited  |
| Node                 |            283.754x |     10,860,104,172 |        13/13 | unaudited  |
| Roc                  |              4.809x |        613,709,337 |        13/13 | unaudited  |
| OCaml 5              |              2.920x |        191,622,221 |        13/13 | unaudited  |
| Koka                 |              7.814x |        577,460,593 |        13/13 | unaudited  |
| Darklang interpreter |         unavailable |        unavailable |         0/13 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              0.344x |        249,711,859 |          9/9 | audited    |
| Rust                 |              1.000x |        581,429,105 |          9/9 | audited    |
| Haskell              |              6.815x |      1,176,601,710 |          9/9 | unaudited  |
| Python               |            121.138x |     30,276,647,100 |          9/9 | unaudited  |
| Node                 |            126.109x |     10,148,127,782 |          9/9 | unaudited  |
| Roc                  |              3.060x |        703,482,546 |          9/9 | unaudited  |
| OCaml 5              |              3.519x |      1,009,117,420 |          9/9 | unaudited  |
| Koka                 |              6.164x |      1,492,787,785 |          9/9 | unaudited  |
| Darklang interpreter |         unavailable |        unavailable |          0/9 | incomplete |

### All 29 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              1.745x |        542,288,677 |        29/29 | audited    |
| Rust                 |              1.000x |        696,060,478 |        29/29 | audited    |
| Haskell              |              4.808x |      1,799,447,198 |        29/29 | unaudited  |
| Python               |            107.159x |     39,090,682,729 |        29/29 | unaudited  |
| Node                 |            285.527x |     25,768,590,662 |        29/29 | unaudited  |
| Roc                  |              3.773x |      1,466,281,340 |        29/29 | unaudited  |
| OCaml 5              |              3.126x |      1,251,598,946 |        29/29 | unaudited  |
| Koka                 |              6.949x |      2,423,636,906 |        29/29 | unaudited  |
| Darklang interpreter |         unavailable |        unavailable |         0/29 | incomplete |
