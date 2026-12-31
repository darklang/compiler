# x86_64 QEMU Benchmark Results

Canonical quick-profile guest instruction counts under pinned QEMU.

**Compiler:** `b08718d7c3b85b9d3ad7ee6ccff0a5d6c972ff62` - Port the December Docker and compiler toolchains
**Generated:** 2026-12-26T18:56:52.808746+00:00
**Track:** `x86_64-quick-qemu`
**Measurement policy:** `qemu-tcg-plugin-guest-insns-v1:qemu-11.2.0:rustc-1.100.1`
See the [suite comparisons](reports/x86_64-quick-qemu.md) for the application result.

**Overall Dark/Rust:** `1.078395x`

| Benchmark       | Dark instructions | Rust instructions | Dark/Rust |
| --------------- | ----------------: | ----------------: | --------: |
| ackermann       |         2,840,993 |         1,700,337 |    1.671x |
| binary_trees    |           938,795 |         4,502,028 |    0.209x |
| collatz         |           760,257 |           841,371 |    0.904x |
| edigits         |         2,382,373 |           322,725 |    7.382x |
| factorial       |             5,426 |           302,378 |    0.018x |
| fannkuch        |           333,507 |           298,407 |    1.118x |
| fasta           |           429,139 |           327,089 |    1.312x |
| fft             |         2,659,039 |           492,474 |    5.399x |
| fib             |           341,628 |           507,813 |    0.673x |
| huffman         |         3,469,567 |           384,223 |    9.030x |
| leibniz         |         2,152,887 |         1,093,560 |    1.969x |
| mandelbrot      |         1,359,284 |         1,257,492 |    1.081x |
| matmul          |            57,253 |           299,702 |    0.191x |
| merkletrees     |           592,903 |           653,022 |    0.908x |
| myers_diff      |         1,442,273 |           521,130 |    2.768x |
| nbody           |           118,419 |           351,126 |    0.337x |
| nqueen          |           529,475 |           694,549 |    0.762x |
| nsieve          |           441,933 |           296,479 |    1.491x |
| pisum           |           155,022 |           340,368 |    0.455x |
| primes          |           156,041 |           393,526 |    0.397x |
| quicksort       |           247,581 |           314,642 |    0.787x |
| raytracer       |         1,818,837 |           489,933 |    3.712x |
| regex_lite      |           308,905 |           346,039 |    0.893x |
| spectral_norm   |           225,024 |           305,688 |    0.736x |
| string_equality |           752,228 |           678,599 |    1.109x |
| sum_to_n        |            54,542 |           294,170 |    0.185x |
| tak             |        56,730,993 |        42,400,277 |    1.338x |
| tinytemplate    |        98,636,375 |           668,663 |  147.513x |
| warden          |           244,921 |           303,070 |    0.808x |
