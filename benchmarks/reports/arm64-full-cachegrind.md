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
| Applications           |        11 |                 11 |          3.026x | `tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| Application components |        10 |                 10 |          1.505x | `fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Benchmark games        |        14 |                 14 |          1.214x | `binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Microbenchmarks        |        12 |                 12 |          0.318x | `ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| All workloads          |        47 |                 47 |          1.118x | `ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render` |

## Stored versions and coverage

| Language             | Version / compiler commit                                                                  | Measured                         | Current rows | Audited current rows | Build flags                                              | Runtime flags       |
| -------------------- | ------------------------------------------------------------------------------------------ | -------------------------------- | ------------ | -------------------- | -------------------------------------------------------- | ------------------- |
| Darklang             | cae3c25370d0d511b7fd8a95287bfafd1f025591                                                   | 2027-01-02T10:01:07+00:00        | 47/47        | 47/47                | not recorded                                             | not recorded        |
| Rust                 | rustc 1.100.1 (20ddd0171 2026-11-25)                                                       | 2027-01-01T17:58:40.385654+00:00 | 47/47        | 47/47                | rustc -C opt-level=3; Cargo --release --locked --offline | not recorded        |
| Haskell              | The Glorious Glasgow Haskell Compilation System, version 9.10.3                            | 2027-01-01T21:56:46.137129+00:00 | 47/47        | 0/47                 | -O2, -j1, -fno-full-laziness                             | not recorded        |
| Python               | Python 3.14.4                                                                              | 2027-01-01T17:59:26.979315+00:00 | 47/47        | 0/47                 | not recorded                                             | not recorded        |
| Node                 | v26.15.1                                                                                   | 2027-01-01T20:25:25.104999+00:00 | 47/47        | 0/47                 | not recorded                                             | --stack-size=400000 |
| Roc                  | roc nightly pre-release, built from commit d73ea10 on Tue Sep  9 09:05:23 UTC 2025         | 2027-01-01T18:01:04.810210+00:00 | 47/47        | 0/47                 | build, --optimize, --max-threads=1                       | not recorded        |
| OCaml 5              | 5.4.0                                                                                      | 2027-01-01T22:00:29.694926+00:00 | 47/47        | 0/47                 | -O3                                                      | not recorded        |
| Koka                 | Koka 3.2.9, 05:27:12 Sep 18 2026 (ghc release version)                                     | 2027-01-01T22:18:03.990520+00:00 | 47/47        | 0/47                 | -O2, --compile, --target=c, --jobs=1                     | not recorded        |
| Darklang interpreter | Darklang CLI v0.0.112, alpha-1e8e434 (latest: v0.0.127, alpha-1a2c0f4 - update available!) | 2027-01-01T21:41:01.190564+00:00 | 47/47        | 0/47                 | not recorded                                             | not recorded        |

Haskell provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Roc provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Koka provenance: Upstream adaptations and shared reference ports; see IMPLEMENTATIONS.md. Output-validated; algorithm parity requires separate review.

Darklang interpreter provenance: Shared Dark sources adapted for interpreter CLI arguments and compatibility syntax; private prepared rundir per workload.

Audited means the measured workload and implementation sources have a current reviewed parity contract.
Output validation alone does not establish algorithm parity.

## Absolute instructions

| Benchmark       |   Darklang |      Rust |    Haskell |      Python |        Node |        Roc |    OCaml 5 |       Koka | Darklang interpreter |
| --------------- | ---------: | --------: | ---------: | ----------: | ----------: | ---------: | ---------: | ---------: | -------------------: |
| ackermann       |  1,893,947 | 1,640,155 |  2,584,509 | 132,246,780 | 531,888,248 |  1,854,463 |  3,042,153 |  3,773,855 |        1,007,458,136 |
| binary_trees    |    633,205 | 4,182,165 |  1,123,314 |  56,896,749 | 524,662,752 |  4,244,363 |    681,763 |  1,274,687 |          276,857,181 |
| collatz         |  1,914,705 | 3,031,450 |  5,253,493 | 326,361,303 | 578,219,046 |  3,976,667 | 10,043,851 | 12,720,754 |        2,320,860,815 |
| edigits         |  1,781,965 |   340,443 | 12,242,497 |  40,504,888 | 530,782,215 |    785,528 |    771,900 |  1,991,346 |          206,633,096 |
| factorial       |      3,006 |   264,452 |    606,628 |  35,356,700 | 515,778,965 |    219,894 |    547,788 |    513,744 |          142,030,706 |
| fannkuch        |  6,509,287 |   448,334 |    736,555 |  46,601,794 | 527,475,986 |  2,496,896 |    894,890 |  4,306,616 |          425,982,508 |
| fasta           |    976,898 |   376,552 | 14,488,865 |  53,767,246 | 540,276,606 |  1,074,892 |  9,034,953 |  5,876,056 |          315,416,844 |
| fft             |    621,634 |   448,823 |    971,548 |  38,362,653 | 528,228,563 |    428,983 |    724,383 |  1,135,864 |          196,780,309 |
| fib             |    689,270 |   767,887 |  1,597,075 |  61,573,892 | 536,802,827 |    848,911 |  1,463,362 |  1,711,411 |          439,442,300 |
| huffman         |  5,090,481 |   867,237 | 13,073,354 | 100,239,869 | 558,798,138 | 11,684,368 |  4,337,966 |  8,672,946 |          604,038,720 |
| leibniz         |    851,840 |   960,748 |  2,496,051 | 140,590,699 | 569,667,579 |  5,522,986 |  3,142,445 | 10,212,602 |          985,200,480 |
| mandelbrot      |  1,550,031 | 1,522,254 | 16,147,862 | 172,779,847 | 539,499,311 |  1,726,041 |  3,299,185 |  2,990,876 |        1,059,904,452 |
| matmul          |    202,937 |   313,322 |    809,855 |  38,399,923 | 518,512,157 |    547,696 |    646,877 |    972,251 |          204,094,864 |
| merkletrees     |    485,881 |   547,026 |  2,638,806 | 286,330,103 | 706,462,613 | 10,098,270 |  3,120,621 | 14,383,003 |        1,140,334,631 |
| myers_diff      |    924,380 |   681,326 |  2,015,014 |  43,160,565 | 530,607,550 |  5,087,238 |  1,887,806 |  4,606,603 |       27,879,964,386 |
| nbody           |    985,495 |   659,962 |  1,627,369 | 128,607,346 | 623,977,787 |  3,211,143 |  1,781,312 | 19,997,464 |          630,066,881 |
| nqueen          |  1,470,198 | 1,465,553 |  2,363,840 | 131,112,097 | 565,598,424 | 63,362,290 |  2,944,671 |  2,020,546 |          719,800,411 |
| nsieve          |    126,961 |   282,921 |    686,544 |  36,401,678 | 520,598,381 |    265,644 |    596,240 |    854,697 |        5,008,525,082 |
| pisum           |     82,929 |   344,593 |    737,620 |  42,615,574 | 520,730,089 |    763,359 |    706,938 |  1,320,772 |          218,622,399 |
| primes          |    435,730 |   696,274 |  2,004,554 |  57,385,787 | 535,387,621 |    835,929 |  3,572,818 | 13,460,483 |          480,957,258 |
| quicksort       |  1,998,896 |   834,415 |  1,724,154 |  42,838,050 | 541,583,860 |    644,646 |  4,052,634 |  1,955,112 |          210,665,171 |
| raytracer       |  1,466,161 |   648,545 |  1,781,466 | 274,444,972 | 617,659,313 |  1,398,546 |  3,082,345 | 31,720,062 |        1,262,952,712 |
| regex_lite      |    312,904 |   412,808 |    869,051 |  56,100,975 | 524,716,332 |    476,693 |    689,519 |    891,959 |          258,480,255 |
| spectral_norm   |    973,245 |   403,820 |    877,448 |  56,185,350 | 527,807,083 |  1,627,437 |  1,193,098 |  3,834,050 |          402,828,098 |
| string_equality |      8,112 |   276,261 |    690,265 |  35,619,051 | 520,241,838 |    230,745 |    551,978 |    533,306 |          152,420,071 |
| sum_to_n        |     52,725 |   264,541 |    697,095 |  44,606,142 | 518,130,320 |    259,623 |    636,715 |    599,194 |          181,251,437 |
| tak             |  1,228,758 | 1,265,266 |  1,738,845 |  63,014,685 | 541,454,694 |  1,137,797 |  1,819,225 |  2,275,933 |          442,879,234 |
| tinytemplate    |  1,475,166 |   412,477 |  2,165,843 |  65,386,220 | 524,136,705 |  1,251,758 |  1,260,768 |  2,848,805 |        3,751,869,109 |
| warden          |    173,944 |   274,085 |    735,838 |  58,196,646 | 524,466,300 |    249,858 |    647,590 |    582,419 |          206,384,707 |
| astar           |  1,066,912 |   578,766 |    980,150 |  41,399,594 | 537,480,046 |  1,783,193 |  1,108,113 |  2,172,702 |          314,849,834 |
| base64_decode   |    154,947 |   278,197 |  1,603,093 |  36,541,054 | 517,681,195 |    352,273 |    755,722 |  1,160,864 |          143,989,507 |
| base64_encode   |    112,741 |   277,367 |  1,935,283 |  36,563,379 | 525,836,803 |    373,118 |    670,111 |  1,345,365 |          142,581,268 |
| constant_fold   |    849,863 | 3,644,026 |  1,066,989 |  50,249,171 | 534,365,389 |  1,558,269 |    997,648 |    985,111 |          394,014,292 |
| deriv           |  2,386,530 | 6,701,394 |  2,214,525 | 130,107,558 | 575,299,280 |  6,970,944 |  2,282,400 |  3,448,888 |          519,771,627 |
| dissimilar      |  1,536,638 |   567,276 |  2,108,226 |  52,410,503 | 529,322,740 |  1,729,049 |  1,130,025 |  4,112,757 |          455,662,250 |
| jql             |    457,619 |   992,719 |  1,660,058 |  60,904,699 | 519,623,112 |    696,898 |    732,982 |    794,582 |          250,820,474 |
| json_decode     |    146,664 |   283,150 |  1,431,301 |  84,052,038 | 516,703,586 |    309,560 |    704,808 |  2,008,579 |          148,170,950 |
| lru             |  1,270,868 |   497,164 |    760,506 |  44,374,754 | 518,643,874 |  1,550,871 |    610,752 |  1,325,803 |          221,479,360 |
| pulldown_cmark  |  1,085,254 |   423,927 |  1,171,277 |  64,922,674 | 522,094,179 |    586,744 |    749,442 |    968,634 |          214,999,780 |
| words_trie      |  2,383,367 |   527,405 |  1,496,875 |  40,727,215 | 533,661,526 |  2,011,009 |  1,031,103 |  2,926,008 |          470,998,460 |
| search_engine   | 16,074,758 | 4,187,121 | 63,627,789 |  56,935,294 | 553,142,714 |  8,451,224 | 17,512,360 | 17,413,150 |          474,828,442 |
| csv_analytics   |  4,686,880 |   811,128 |  4,124,073 |  46,694,025 | 525,898,267 |  1,514,752 |  1,400,349 |  3,769,492 |       16,023,086,701 |
| css_minify      |  2,687,071 |   835,567 | 12,480,474 |  43,603,283 | 526,381,101 |  1,712,478 |  1,816,888 |  2,735,520 |          241,375,939 |
| source_stats    |  1,212,142 |   469,668 |  4,004,665 |  50,050,621 | 530,664,362 |  1,258,761 |  1,114,058 |  1,901,422 |          229,035,829 |
| python_lint     |  4,677,078 |   601,230 |  4,200,883 |  38,938,190 | 520,116,847 |  1,203,454 |  1,381,668 |  2,929,169 |          239,958,893 |
| js_minify       |  2,098,129 |   749,672 |  5,028,209 |  65,488,292 | 529,095,412 |  1,614,613 |  1,533,140 |  2,860,351 |          383,280,979 |
| svg_render      |  5,632,779 | 1,323,791 | 12,513,887 | 156,978,333 | 598,903,301 |  2,839,896 |  4,836,501 | 12,278,215 |          909,666,039 |

## Instructions relative to Rust

Ratios for unaudited implementations are informational comparisons of validated output.

| Benchmark       | Darklang |   Rust | Haskell |   Python |      Node |     Roc | OCaml 5 |    Koka | Darklang interpreter |
| --------------- | -------: | -----: | ------: | -------: | --------: | ------: | ------: | ------: | -------------------: |
| ackermann       |   1.155x | 1.000x |  1.576x |  80.631x |  324.291x |  1.131x |  1.855x |  2.301x |             614.246x |
| binary_trees    |   0.151x | 1.000x |  0.269x |  13.605x |  125.452x |  1.015x |  0.163x |  0.305x |              66.199x |
| collatz         |   0.632x | 1.000x |  1.733x | 107.658x |  190.740x |  1.312x |  3.313x |  4.196x |             765.594x |
| edigits         |   5.234x | 1.000x | 35.960x | 118.977x | 1559.093x |  2.307x |  2.267x |  5.849x |             606.954x |
| factorial       |   0.011x | 1.000x |  2.294x | 133.698x | 1950.369x |  0.832x |  2.071x |  1.943x |             537.076x |
| fannkuch        |  14.519x | 1.000x |  1.643x | 103.944x | 1176.525x |  5.569x |  1.996x |  9.606x |             950.145x |
| fasta           |   2.594x | 1.000x | 38.478x | 142.788x | 1434.799x |  2.855x | 23.994x | 15.605x |             837.645x |
| fft             |   1.385x | 1.000x |  2.165x |  85.474x | 1176.920x |  0.956x |  1.614x |  2.531x |             438.436x |
| fib             |   0.898x | 1.000x |  2.080x |  80.186x |  699.065x |  1.106x |  1.906x |  2.229x |             572.275x |
| huffman         |   5.870x | 1.000x | 15.075x | 115.585x |  644.343x | 13.473x |  5.002x | 10.001x |             696.509x |
| leibniz         |   0.887x | 1.000x |  2.598x | 146.335x |  592.942x |  5.749x |  3.271x | 10.630x |            1025.452x |
| mandelbrot      |   1.018x | 1.000x | 10.608x | 113.503x |  354.408x |  1.134x |  2.167x |  1.965x |             696.273x |
| matmul          |   0.648x | 1.000x |  2.585x | 122.557x | 1654.886x |  1.748x |  2.065x |  3.103x |             651.390x |
| merkletrees     |   0.888x | 1.000x |  4.824x | 523.431x | 1291.461x | 18.460x |  5.705x | 26.293x |            2084.608x |
| myers_diff      |   1.357x | 1.000x |  2.957x |  63.348x |  778.787x |  7.467x |  2.771x |  6.761x |           40920.153x |
| nbody           |   1.493x | 1.000x |  2.466x | 194.871x |  945.475x |  4.866x |  2.699x | 30.301x |             954.702x |
| nqueen          |   1.003x | 1.000x |  1.613x |  89.463x |  385.928x | 43.234x |  2.009x |  1.379x |             491.146x |
| nsieve          |   0.449x | 1.000x |  2.427x | 128.664x | 1840.084x |  0.939x |  2.107x |  3.021x |           17702.910x |
| pisum           |   0.241x | 1.000x |  2.141x | 123.669x | 1511.145x |  2.215x |  2.052x |  3.833x |             634.437x |
| primes          |   0.626x | 1.000x |  2.879x |  82.418x |  768.932x |  1.201x |  5.131x | 19.332x |             690.759x |
| quicksort       |   2.396x | 1.000x |  2.066x |  51.339x |  649.058x |  0.773x |  4.857x |  2.343x |             252.470x |
| raytracer       |   2.261x | 1.000x |  2.747x | 423.170x |  952.377x |  2.156x |  4.753x | 48.910x |            1947.363x |
| regex_lite      |   0.758x | 1.000x |  2.105x | 135.901x | 1271.091x |  1.155x |  1.670x |  2.161x |             626.151x |
| spectral_norm   |   2.410x | 1.000x |  2.173x | 139.135x | 1307.036x |  4.030x |  2.955x |  9.494x |             997.544x |
| string_equality |   0.029x | 1.000x |  2.499x | 128.933x | 1883.153x |  0.835x |  1.998x |  1.930x |             551.725x |
| sum_to_n        |   0.199x | 1.000x |  2.635x | 168.617x | 1958.601x |  0.981x |  2.407x |  2.265x |             685.154x |
| tak             |   0.971x | 1.000x |  1.374x |  49.804x |  427.937x |  0.899x |  1.438x |  1.799x |             350.029x |
| tinytemplate    |   3.576x | 1.000x |  5.251x | 158.521x | 1270.705x |  3.035x |  3.057x |  6.907x |            9095.947x |
| warden          |   0.635x | 1.000x |  2.685x | 212.331x | 1913.517x |  0.912x |  2.363x |  2.125x |             752.995x |
| astar           |   1.843x | 1.000x |  1.694x |  71.531x |  928.666x |  3.081x |  1.915x |  3.754x |             544.002x |
| base64_decode   |   0.557x | 1.000x |  5.762x | 131.350x | 1860.844x |  1.266x |  2.716x |  4.173x |             517.581x |
| base64_encode   |   0.406x | 1.000x |  6.977x | 131.823x | 1895.816x |  1.345x |  2.416x |  4.850x |             514.053x |
| constant_fold   |   0.233x | 1.000x |  0.293x |  13.789x |  146.641x |  0.428x |  0.274x |  0.270x |             108.126x |
| deriv           |   0.356x | 1.000x |  0.330x |  19.415x |   85.848x |  1.040x |  0.341x |  0.515x |              77.562x |
| dissimilar      |   2.709x | 1.000x |  3.716x |  92.390x |  933.096x |  3.048x |  1.992x |  7.250x |             803.246x |
| jql             |   0.461x | 1.000x |  1.672x |  61.351x |  523.434x |  0.702x |  0.738x |  0.800x |             252.660x |
| json_decode     |   0.518x | 1.000x |  5.055x | 296.846x | 1824.840x |  1.093x |  2.489x |  7.094x |             523.295x |
| lru             |   2.556x | 1.000x |  1.530x |  89.256x | 1043.205x |  3.119x |  1.228x |  2.667x |             445.486x |
| pulldown_cmark  |   2.560x | 1.000x |  2.763x | 153.146x | 1231.566x |  1.384x |  1.768x |  2.285x |             507.162x |
| words_trie      |   4.519x | 1.000x |  2.838x |  77.222x | 1011.863x |  3.813x |  1.955x |  5.548x |             893.049x |
| search_engine   |   3.839x | 1.000x | 15.196x |  13.598x |  132.106x |  2.018x |  4.182x |  4.159x |             113.402x |
| csv_analytics   |   5.778x | 1.000x |  5.084x |  57.567x |  648.354x |  1.867x |  1.726x |  4.647x |           19754.079x |
| css_minify      |   3.216x | 1.000x | 14.937x |  52.184x |  629.969x |  2.049x |  2.174x |  3.274x |             288.877x |
| source_stats    |   2.581x | 1.000x |  8.527x | 106.566x | 1129.871x |  2.680x |  2.372x |  4.048x |             487.655x |
| python_lint     |   7.779x | 1.000x |  6.987x |  64.764x |  865.088x |  2.002x |  2.298x |  4.872x |             399.113x |
| js_minify       |   2.799x | 1.000x |  6.707x |  87.356x |  705.769x |  2.154x |  2.045x |  3.815x |             511.265x |
| svg_render      |   4.255x | 1.000x |  9.453x | 118.582x |  452.415x |  2.145x |  3.654x |  9.275x |             687.167x |

## Aggregate comparisons

Fixed workload sets keep averages comparable as language coverage grows.
Geometric means are informational unless every included row is audited.

### Applications

`tinytemplate`, `dissimilar`, `jql`, `pulldown_cmark`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity    |
| -------------------- | ------------------: | -----------------: | -----------: | --------- |
| Darklang             |              3.026x |         41,623,514 |        11/11 | audited   |
| Rust                 |              1.000x |         11,374,576 |        11/11 | audited   |
| Haskell              |              6.044x |        113,085,384 |        11/11 | unaudited |
| Python               |             74.662x |        702,312,134 |        11/11 | unaudited |
| Node                 |            673.207x |      5,879,378,740 |        11/11 | unaudited |
| Roc                  |              1.969x |         22,859,627 |        11/11 | unaudited |
| OCaml 5              |              2.172x |         33,468,181 |        11/11 | unaudited |
| Koka                 |              3.987x |         52,612,097 |        11/11 | unaudited |
| Darklang interpreter |            748.685x |     23,174,584,435 |        11/11 | unaudited |

### Application components

`fft`, `huffman`, `myers_diff`, `raytracer`, `regex_lite`, `warden`, `astar`, `constant_fold`, `lru`, `words_trie`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity    |
| -------------------- | ------------------: | -----------------: | -----------: | --------- |
| Darklang             |              1.505x |         14,160,514 |        10/10 | audited   |
| Rust                 |              1.000x |          8,580,185 |        10/10 | audited   |
| Haskell              |              2.243x |         23,750,791 |        10/10 | unaudited |
| Python               |             93.662x |        747,256,414 |        10/10 | unaudited |
| Node                 |            849.906x |      5,408,627,031 |        10/10 | unaudited |
| Roc                  |              2.256x |         26,229,028 |        10/10 | unaudited |
| OCaml 5              |              1.872x |         15,117,225 |        10/10 | unaudited |
| Koka                 |              3.768x |         55,019,477 |        10/10 | unaudited |
| Darklang interpreter |            876.785x |     31,809,943,035 |        10/10 | unaudited |

### Benchmark games

`binary_trees`, `edigits`, `fannkuch`, `fasta`, `mandelbrot`, `matmul`, `merkletrees`, `nbody`, `nqueen`, `nsieve`, `primes`, `quicksort`, `spectral_norm`, `deriv`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity    |
| -------------------- | ------------------: | -----------------: | -----------: | --------- |
| Darklang             |              1.214x |         20,517,259 |        14/14 | audited   |
| Rust                 |              1.000x |         18,774,435 |        14/14 | audited   |
| Haskell              |              2.923x |         59,686,188 |        14/14 | unaudited |
| Python               |             94.433x |      1,277,918,416 |        14/14 | unaudited |
| Node                 |            716.530x |      7,777,924,076 |        14/14 | unaudited |
| Roc                  |              2.691x |         97,891,719 |        14/14 | unaudited |
| OCaml 5              |              2.318x |         34,873,362 |        14/14 | unaudited |
| Koka                 |              4.451x |         77,366,075 |        14/14 | unaudited |
| Darklang interpreter |            666.121x |     11,601,838,104 |        14/14 | unaudited |

### Microbenchmarks

`ackermann`, `collatz`, `factorial`, `fib`, `leibniz`, `pisum`, `string_equality`, `sum_to_n`, `tak`, `base64_decode`, `base64_encode`, `json_decode`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity    |
| -------------------- | ------------------: | -----------------: | -----------: | --------- |
| Darklang             |              0.318x |          7,139,644 |        12/12 | audited   |
| Rust                 |              1.000x |          9,654,067 |        12/12 | audited   |
| Haskell              |              2.673x |         21,371,258 |        12/12 | unaudited |
| Python               |            120.500x |      1,039,141,297 |        12/12 | unaudited |
| Node                 |            978.226x |      6,393,135,190 |        12/12 | unaudited |
| Roc                  |              1.302x |         15,849,396 |        12/12 | unaudited |
| OCaml 5              |              2.267x |         24,085,096 |        12/12 | unaudited |
| Koka                 |              3.339x |         38,176,379 |        12/12 | unaudited |
| Darklang interpreter |            588.689x |      6,324,907,303 |        12/12 | unaudited |

### All 47 workloads (historical comparison)

`ackermann`, `binary_trees`, `collatz`, `edigits`, `factorial`, `fannkuch`, `fasta`, `fft`, `fib`, `huffman`, `leibniz`, `mandelbrot`, `matmul`, `merkletrees`, `myers_diff`, `nbody`, `nqueen`, `nsieve`, `pisum`, `primes`, `quicksort`, `raytracer`, `regex_lite`, `spectral_norm`, `string_equality`, `sum_to_n`, `tak`, `tinytemplate`, `warden`, `astar`, `base64_decode`, `base64_encode`, `constant_fold`, `deriv`, `dissimilar`, `jql`, `json_decode`, `lru`, `pulldown_cmark`, `words_trie`, `search_engine`, `csv_analytics`, `css_minify`, `source_stats`, `python_lint`, `js_minify`, `svg_render`.

| Language             | Instructions / Rust | Total instructions | Current rows | Parity    |
| -------------------- | ------------------: | -----------------: | -----------: | --------- |
| Darklang             |              1.118x |         83,440,931 |        47/47 | audited   |
| Rust                 |              1.000x |         48,383,263 |        47/47 | audited   |
| Haskell              |              3.201x |        217,893,621 |        47/47 | unaudited |
| Python               |             94.955x |      3,766,628,261 |        47/47 | unaudited |
| Node                 |            792.847x |     25,459,065,037 |        47/47 | unaudited |
| Roc                  |              2.002x |        162,829,770 |        47/47 | unaudited |
| OCaml 5              |              2.169x |        107,543,864 |        47/47 | unaudited |
| Koka                 |              3.890x |        223,174,028 |        47/47 | unaudited |
| Darklang interpreter |            703.265x |     72,911,272,877 |        47/47 | unaudited |
