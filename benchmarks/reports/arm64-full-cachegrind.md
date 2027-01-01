# arm64-full-cachegrind comparison

Architecture: `arm64`. Profile: `full`.

Measurement policy: `cachegrind-ir-v1:cache-sim=no,branch-sim=no,extract=summary-I-refs`.

Current workload contract: `38bfe2c0fffa26d403aff38351a9a8d3b3ec52e2e58c75ed857e71786bc3e935`.

Instruction counts include runtime and startup work; they are not elapsed-time speed ratios.

Snapshots are independent. Stale values are retained for provenance and excluded from ratios.

## Darklang instructions relative to Rust

Each geometric mean requires a current, audited Darklang/Rust pair for every workload.

| Suite                  | Workloads | Audited Rust pairs | Darklang / Rust | Programs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ---------------------- | --------: | -----------------: | --------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Applications           |        11 |                 11 |         11.483x | `tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| Application components |        10 |                 10 |          2.660x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Benchmark games        |        14 |                 14 |          2.778x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Microbenchmarks        |        12 |                 12 |          0.784x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| All workloads          |        47 |                 47 |          2.778x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render` |

## Stored versions and coverage

| Language             | Version / compiler commit                                                          | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags       |
| -------------------- | ---------------------------------------------------------------------------------- | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------------- |
| Darklang             | 56d816e7640807ad6858fd4ab75faf13b8910775                                           | 2027-01-01T18:00:41+00:00        | 47/47        | 47/47                | not recorded                                             | not recorded        |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)                                               | 2027-01-01T16:14:43.182466+00:00 | 47/47        | 47/47                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded        |
| Haskell              | The Glorious Glasgow Haskell Compilation System, version 9.10.3                    | 2026-09-30T23:16:41.656847+00:00 | 29/47        | 0/29                 | -O2, -j1, -fno-full-laziness                             | not recorded        |
| Python               | Python 3.14.4                                                                      | 2027-01-01T16:16:14.780782+00:00 | 47/47        | 0/47                 | not recorded                                             | not recorded        |
| Node                 | v26.10.0                                                                           | 2026-09-30T22:53:19.949001+00:00 | 29/47        | 0/29                 | not recorded                                             | --stack-size=400000 |
| Roc                  | roc nightly pre-release, built from commit d73ea10 on Tue Sep  9 09:05:23 UTC 2025 | 2027-01-01T16:14:36.431278+00:00 | 47/47        | 0/47                 | build, --optimize, --max-threads=1                       | not recorded        |
| OCaml 5              | 5.4.0                                                                              | 2026-09-30T23:16:31.761763+00:00 | 29/47        | 0/29                 | -O3                                                      | not recorded        |
| Koka                 | Koka 3.2.9, 05:27:12 Sep 18 2026 (ghc release version)                             | 2026-09-30T23:07:50.973016+00:00 | 29/47        | 0/29                 | -O2, --compile, --target=c, --jobs=1                     | not recorded        |
| Darklang interpreter | Darklang CLI alpha-0b3888d (unable to check for updates)                           | 2026-09-30T23:50:09.003682+00:00 | 0/47         | 0/0                  | not recorded                                             | not recorded        |

Haskell provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Roc provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Koka provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Darklang interpreter provenance: Shared Dark sources adapted for interpreter CLI arguments and compatibility syntax; private prepared rundir per workload.

Audited means the measured workload and implementation sources have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |    Darklang |        Rust |                Haskell |         Python |                   Node |         Roc |                OCaml 5 |                   Koka |           Darklang interpreter |
| --------------- | ----------: | ----------: | ---------------------: | -------------: | ---------------------: | ----------: | ---------------------: | ---------------------: | -----------------------------: |
| ackermann       | 122,785,998 |  89,563,179 |            233,400,994 |  7,435,357,587 |          1,516,835,463 | 106,274,443 |            162,424,125 |            212,597,040 | 289,145,313,294 (stale source) |
| binary_trees    |  10,324,326 |  63,866,754 |              8,898,851 |    340,834,375 |            582,470,517 |  65,692,215 |              2,707,513 |             12,819,368 |   5,814,696,606 (stale source) |
| collatz         |  52,265,252 |  76,637,858 |            128,727,727 |  8,205,494,903 |            833,796,066 | 102,248,450 |            259,426,181 |            335,589,458 | 425,260,861,507 (stale source) |
| edigits         |  10,388,346 |     659,331 |            265,141,921 |     59,089,061 |            562,343,833 |   2,701,224 |              1,713,357 |              7,796,510 |   1,522,774,854 (stale source) |
| factorial       |       3,205 |     974,691 |            125,292,326 |    175,023,231 |            730,737,936 |   4,802,836 |             11,868,178 |             19,634,045 |   5,357,225,486 (stale source) |
| fannkuch        |  65,096,991 |   1,711,862 |              1,718,122 |    121,177,434 |            591,338,572 |  21,344,356 |              3,335,411 |             33,097,145 |   6,033,536,974 (stale source) |
| fasta           |   3,472,151 |     707,506 |             57,213,413 |    101,584,875 |            609,808,280 |   3,610,727 |             34,650,553 |             21,762,398 |   6,014,617,633 (stale source) |
| fft             |     658,641 |     449,087 |                973,158 |     38,243,502 |            536,253,760 |     428,980 |                722,584 |              1,137,083 |     278,252,826 (stale source) |
| fib             |   7,628,986 |   5,862,498 |             11,719,410 |    328,928,829 |            748,863,281 |   7,210,339 |             10,714,525 |             13,857,117 |  14,454,720,917 (stale source) |
| huffman         |  20,910,659 |   2,568,109 |             51,915,841 |    265,967,844 |            677,109,249 | 129,949,007 |             19,822,679 |             33,179,408 |   8,317,129,570 (stale source) |
| leibniz         |  17,001,885 |  14,261,014 |             38,600,186 |  2,143,028,008 |          1,452,648,330 | 106,381,787 |             50,795,138 |            194,513,856 | 147,544,535,529 (stale source) |
| mandelbrot      |  15,140,221 |  12,563,900 |            152,762,299 |  1,379,262,081 |          1,603,591,927 |  14,596,279 |             27,494,555 |             24,805,233 |  75,903,469,772 (stale source) |
| matmul          |   3,586,907 |     653,800 |              2,291,323 |     53,730,314 |            553,659,724 |   3,527,229 |              1,387,961 |              4,612,594 |   2,849,175,849 (stale source) |
| merkletrees     |   3,869,184 |   2,525,632 |             16,803,531 |  2,037,416,256 |          1,598,893,490 |  79,255,097 |             21,266,422 |            111,489,582 |  46,987,635,452 (stale source) |
| myers_diff      |     949,313 |     681,556 |              2,015,809 |     43,052,218 |            541,452,321 |   5,087,246 |              1,886,025 |              4,607,829 |  49,678,067,699 (stale source) |
| nbody           |  10,352,624 |   4,206,232 |             10,853,927 |    893,736,186 |          1,303,265,830 |  30,086,346 |             12,867,536 |            195,226,396 |  24,304,253,249 (stale source) |
| nqueen          |   6,923,924 |   5,917,332 |              8,914,559 |    496,905,237 |            578,875,108 | 334,831,371 |             11,932,641 |              7,613,051 |  18,125,344,494 (stale source) |
| nsieve          |   7,054,191 |     372,535 |              1,044,317 |     41,272,443 |            536,073,290 |     467,942 |                805,016 |              2,374,896 |   1,356,945,184 (stale source) |
| pisum           |     803,272 |   1,064,900 |              2,029,711 |    108,282,208 |            576,664,517 |   5,652,929 |              2,145,234 |              8,619,235 |   4,600,202,460 (stale source) |
| primes          |   1,074,218 |   1,362,367 |              4,260,329 |     87,160,956 |            774,931,671 |   1,654,723 |              8,788,415 |             29,391,711 |   4,415,323,348 (stale source) |
| quicksort       |  22,442,574 |   5,976,400 |             12,134,973 |    105,140,033 |            640,449,577 |  17,955,128 |             41,908,136 |             15,403,032 |   3,248,091,566 (stale source) |
| raytracer       |  14,621,185 |   4,071,826 |             12,276,041 |  1,813,201,999 |          1,405,135,093 |  11,652,581 |             25,835,658 |            310,136,778 |  32,144,683,021 (stale source) |
| regex_lite      |     325,402 |     413,076 |                867,990 |     55,970,335 |            531,166,575 |     476,697 |                687,752 |                893,174 |     382,682,381 (stale source) |
| spectral_norm   |  26,105,532 |   4,912,889 |              9,857,137 |    748,924,113 |            924,402,353 |  38,000,112 |             22,764,705 |            111,068,677 |  49,626,407,032 (stale source) |
| string_equality |   1,167,670 |   1,472,013 |            194,765,556 |     69,206,589 |            543,387,761 |   6,804,781 |              2,981,067 |              5,951,367 |     769,239,043 (stale source) |
| sum_to_n        |      52,828 |     264,823 |             10,940,691 |    942,148,049 |            901,837,453 |   4,251,437 |              9,547,733 |              9,589,288 |  26,390,505,010 (stale source) |
| tak             |  48,001,332 | 391,113,664 |            431,125,109 | 10,868,903,583 |          2,843,356,975 | 359,864,080 |            499,215,239 |            692,436,379 | 474,568,017,657 (stale source) |
| tinytemplate    |  24,692,197 |     414,946 |              2,164,752 |     65,244,707 |            538,603,746 |   1,251,774 |              1,258,729 |              2,850,619 |   5,677,129,280 (stale source) |
| warden          |     241,269 |     274,342 |                737,195 |     58,137,316 |            530,637,964 |     249,905 |                645,878 |                583,637 |     292,693,946 (stale source) |
| astar           |  11,423,119 |   1,778,551 | missing implementation |     61,374,048 | missing implementation |  14,642,843 | missing implementation | missing implementation |                   not measured |
| base64_decode   |   1,726,085 |     370,852 | missing implementation |     36,807,885 | missing implementation |   1,251,829 | missing implementation | missing implementation |                   not measured |
| base64_encode   |   1,389,967 |     345,426 | missing implementation |     36,653,019 | missing implementation |   1,405,694 | missing implementation | missing implementation |                   not measured |
| constant_fold   |   3,930,090 |  15,892,445 | missing implementation |     95,300,744 | missing implementation |   5,686,139 | missing implementation | missing implementation |                   not measured |
| deriv           |  15,063,492 |  38,082,713 | missing implementation |    610,276,114 | missing implementation |  40,199,338 | missing implementation | missing implementation |                   not measured |
| dissimilar      |   7,363,229 |   1,424,813 | missing implementation |    110,589,111 | missing implementation |   7,219,645 | missing implementation | missing implementation |                   not measured |
| jql             |  12,686,140 |  12,298,089 | missing implementation |     68,470,439 | missing implementation |   7,842,190 | missing implementation | missing implementation |                   not measured |
| json_decode     |  14,246,145 |     346,149 | missing implementation |     84,493,166 | missing implementation |     671,737 | missing implementation | missing implementation |                   not measured |
| lru             | 164,562,185 |   8,550,234 | missing implementation |    146,944,351 | missing implementation |  65,771,846 | missing implementation | missing implementation |                   not measured |
| pulldown_cmark  |  16,079,501 |   1,564,268 | missing implementation |     80,663,874 | missing implementation |   4,160,522 | missing implementation | missing implementation |                   not measured |
| words_trie      |  26,804,369 |   1,912,318 | missing implementation |     89,983,798 | missing implementation |  22,667,998 | missing implementation | missing implementation |                   not measured |
| search_engine   |  54,704,495 |   5,736,565 | missing implementation |     67,668,235 | missing implementation |  12,973,238 | missing implementation | missing implementation |                   not measured |
| csv_analytics   | 111,604,427 |   5,802,833 | missing implementation |     63,227,586 | missing implementation |  13,735,554 | missing implementation | missing implementation |                   not measured |
| css_minify      |  34,739,830 |   6,064,873 | missing implementation |     98,069,913 | missing implementation |  16,215,965 | missing implementation | missing implementation |                   not measured |
| source_stats    |  63,550,943 |   2,107,805 | missing implementation |    110,536,738 | missing implementation |   9,750,354 | missing implementation | missing implementation |                   not measured |
| python_lint     |  93,959,683 |   4,853,427 | missing implementation |     66,030,132 | missing implementation |  13,558,440 | missing implementation | missing implementation |                   not measured |
| js_minify       |  94,235,569 |   4,449,801 | missing implementation |    128,613,893 | missing implementation |  12,359,119 | missing implementation | missing implementation |                   not measured |
| svg_render      |  63,998,421 |   5,923,290 | missing implementation |    422,037,404 | missing implementation |  14,621,820 | missing implementation | missing implementation |                   not measured |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust |     Haskell |    Python |        Node |     Roc |     OCaml 5 |        Koka | Darklang interpreter |
| --------------- | -------: | -----: | ----------: | --------: | ----------: | ------: | ----------: | ----------: | -------------------: |
| ackermann       |   1.371x | 1.000x |      2.606x |   83.018x |     16.936x |  1.187x |      1.814x |      2.374x |          unavailable |
| binary_trees    |   0.162x | 1.000x |      0.139x |    5.337x |      9.120x |  1.029x |      0.042x |      0.201x |          unavailable |
| collatz         |   0.682x | 1.000x |      1.680x |  107.068x |     10.880x |  1.334x |      3.385x |      4.379x |          unavailable |
| edigits         |  15.756x | 1.000x |    402.138x |   89.620x |    852.901x |  4.097x |      2.599x |     11.825x |          unavailable |
| factorial       |   0.003x | 1.000x |    128.546x |  179.568x |    749.712x |  4.928x |     12.176x |     20.144x |          unavailable |
| fannkuch        |  38.027x | 1.000x |      1.004x |   70.787x |    345.436x | 12.469x |      1.948x |     19.334x |          unavailable |
| fasta           |   4.908x | 1.000x |     80.866x |  143.582x |    861.913x |  5.103x |     48.976x |     30.759x |          unavailable |
| fft             |   1.467x | 1.000x |      2.167x |   85.158x |   1194.098x |  0.955x |      1.609x |      2.532x |          unavailable |
| fib             |   1.301x | 1.000x |      1.999x |   56.107x |    127.738x |  1.230x |      1.828x |      2.364x |          unavailable |
| huffman         |   8.142x | 1.000x |     20.216x |  103.566x |    263.661x | 50.601x |      7.719x |     12.920x |          unavailable |
| leibniz         |   1.192x | 1.000x |      2.707x |  150.272x |    101.862x |  7.460x |      3.562x |     13.640x |          unavailable |
| mandelbrot      |   1.205x | 1.000x |     12.159x |  109.780x |    127.635x |  1.162x |      2.188x |      1.974x |          unavailable |
| matmul          |   5.486x | 1.000x |      3.505x |   82.182x |    846.833x |  5.395x |      2.123x |      7.055x |          unavailable |
| merkletrees     |   1.532x | 1.000x |      6.653x |  806.696x |    633.067x | 31.380x |      8.420x |     44.143x |          unavailable |
| myers_diff      |   1.393x | 1.000x |      2.958x |   63.168x |    794.436x |  7.464x |      2.767x |      6.761x |          unavailable |
| nbody           |   2.461x | 1.000x |      2.580x |  212.479x |    309.842x |  7.153x |      3.059x |     46.414x |          unavailable |
| nqueen          |   1.170x | 1.000x |      1.507x |   83.975x |     97.827x | 56.585x |      2.017x |      1.287x |          unavailable |
| nsieve          |  18.936x | 1.000x |      2.803x |  110.788x |   1438.988x |  1.256x |      2.161x |      6.375x |          unavailable |
| pisum           |   0.754x | 1.000x |      1.906x |  101.683x |    541.520x |  5.308x |      2.014x |      8.094x |          unavailable |
| primes          |   0.788x | 1.000x |      3.127x |   63.978x |    568.813x |  1.215x |      6.451x |     21.574x |          unavailable |
| quicksort       |   3.755x | 1.000x |      2.030x |   17.593x |    107.163x |  3.004x |      7.012x |      2.577x |          unavailable |
| raytracer       |   3.591x | 1.000x |      3.015x |  445.304x |    345.087x |  2.862x |      6.345x |     76.167x |          unavailable |
| regex_lite      |   0.788x | 1.000x |      2.101x |  135.496x |   1285.881x |  1.154x |      1.665x |      2.162x |          unavailable |
| spectral_norm   |   5.314x | 1.000x |      2.006x |  152.441x |    188.159x |  7.735x |      4.634x |     22.608x |          unavailable |
| string_equality |   0.793x | 1.000x |    132.312x |   47.015x |    369.146x |  4.623x |      2.025x |      4.043x |          unavailable |
| sum_to_n        |   0.199x | 1.000x |     41.313x | 3557.652x |   3405.435x | 16.054x |     36.053x |     36.210x |          unavailable |
| tak             |   0.123x | 1.000x |      1.102x |   27.790x |      7.270x |  0.920x |      1.276x |      1.770x |          unavailable |
| tinytemplate    |  59.507x | 1.000x |      5.217x |  157.237x |   1298.009x |  3.017x |      3.033x |      6.870x |          unavailable |
| warden          |   0.879x | 1.000x |      2.687x |  211.915x |   1934.221x |  0.911x |      2.354x |      2.127x |          unavailable |
| astar           |   6.423x | 1.000x | unavailable |   34.508x | unavailable |  8.233x | unavailable | unavailable |          unavailable |
| base64_decode   |   4.654x | 1.000x | unavailable |   99.252x | unavailable |  3.376x | unavailable | unavailable |          unavailable |
| base64_encode   |   4.024x | 1.000x | unavailable |  106.110x | unavailable |  4.069x | unavailable | unavailable |          unavailable |
| constant_fold   |   0.247x | 1.000x | unavailable |    5.997x | unavailable |  0.358x | unavailable | unavailable |          unavailable |
| deriv           |   0.396x | 1.000x | unavailable |   16.025x | unavailable |  1.056x | unavailable | unavailable |          unavailable |
| dissimilar      |   5.168x | 1.000x | unavailable |   77.617x | unavailable |  5.067x | unavailable | unavailable |          unavailable |
| jql             |   1.032x | 1.000x | unavailable |    5.568x | unavailable |  0.638x | unavailable | unavailable |          unavailable |
| json_decode     |  41.156x | 1.000x | unavailable |  244.095x | unavailable |  1.941x | unavailable | unavailable |          unavailable |
| lru             |  19.247x | 1.000x | unavailable |   17.186x | unavailable |  7.692x | unavailable | unavailable |          unavailable |
| pulldown_cmark  |  10.279x | 1.000x | unavailable |   51.567x | unavailable |  2.660x | unavailable | unavailable |          unavailable |
| words_trie      |  14.017x | 1.000x | unavailable |   47.055x | unavailable | 11.854x | unavailable | unavailable |          unavailable |
| search_engine   |   9.536x | 1.000x | unavailable |   11.796x | unavailable |  2.261x | unavailable | unavailable |          unavailable |
| csv_analytics   |  19.233x | 1.000x | unavailable |   10.896x | unavailable |  2.367x | unavailable | unavailable |          unavailable |
| css_minify      |   5.728x | 1.000x | unavailable |   16.170x | unavailable |  2.674x | unavailable | unavailable |          unavailable |
| source_stats    |  30.150x | 1.000x | unavailable |   52.442x | unavailable |  4.626x | unavailable | unavailable |          unavailable |
| python_lint     |  19.359x | 1.000x | unavailable |   13.605x | unavailable |  2.794x | unavailable | unavailable |          unavailable |
| js_minify       |  21.177x | 1.000x | unavailable |   28.903x | unavailable |  2.777x | unavailable | unavailable |          unavailable |
| svg_render      |  10.805x | 1.000x | unavailable |   71.251x | unavailable |  2.469x | unavailable | unavailable |          unavailable |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |             11.483x |        577,614,435 |        11/11 | audited    |
| Rust                 |              1.000x |         50,640,710 |        11/11 | audited    |
| Haskell              |         unavailable |        unavailable |         1/11 | incomplete |
| Python               |             28.656x |      1,281,152,032 |        11/11 | unaudited  |
| Node                 |         unavailable |        unavailable |         1/11 | incomplete |
| Roc                  |              2.574x |        113,688,621 |        11/11 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         1/11 | incomplete |
| Koka                 |         unavailable |        unavailable |         1/11 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/11 | incomplete |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.660x |        244,426,232 |        10/10 | audited    |
| Rust                 |              1.000x |         36,591,544 |        10/10 | audited    |
| Haskell              |         unavailable |        unavailable |         6/10 | incomplete |
| Python               |             64.214x |      2,668,176,155 |        10/10 | unaudited  |
| Node                 |         unavailable |        unavailable |         6/10 | incomplete |
| Roc                  |              3.519x |        256,613,242 |        10/10 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         6/10 | incomplete |
| Koka                 |         unavailable |        unavailable |         6/10 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/10 | incomplete |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.778x |        200,894,681 |        14/14 | audited    |
| Rust                 |              1.000x |        143,519,253 |        14/14 | audited    |
| Haskell              |         unavailable |        unavailable |        13/14 | incomplete |
| Python               |             75.409x |      7,076,509,478 |        14/14 | unaudited  |
| Node                 |         unavailable |        unavailable |        13/14 | incomplete |
| Roc                  |              4.324x |        653,922,087 |        14/14 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        13/14 | incomplete |
| Koka                 |         unavailable |        unavailable |        13/14 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/14 | incomplete |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              0.784x |        267,072,625 |        12/12 | audited    |
| Rust                 |              1.000x |        582,277,067 |        12/12 | audited    |
| Haskell              |         unavailable |        unavailable |         9/12 | incomplete |
| Python               |            126.220x |     30,434,327,057 |        12/12 | unaudited  |
| Node                 |         unavailable |        unavailable |         9/12 | incomplete |
| Roc                  |              3.067x |        706,820,342 |        12/12 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |         9/12 | incomplete |
| Koka                 |         unavailable |        unavailable |         9/12 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/12 | incomplete |

### All 47 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity     |
| -------------------- | ------------------: | -----------------: | -----------: | ---------- |
| Darklang             |              2.778x |      1,290,007,973 |        47/47 | audited    |
| Rust                 |              1.000x |        813,028,574 |        47/47 | audited    |
| Haskell              |         unavailable |        unavailable |        29/47 | incomplete |
| Python               |             66.274x |     41,460,164,722 |        47/47 | unaudited  |
| Node                 |         unavailable |        unavailable |        29/47 | incomplete |
| Roc                  |              3.358x |      1,731,044,292 |        47/47 | unaudited  |
| OCaml 5              |         unavailable |        unavailable |        29/47 | incomplete |
| Koka                 |         unavailable |        unavailable |        29/47 | incomplete |
| Darklang interpreter |         unavailable |        unavailable |         0/47 | incomplete |
