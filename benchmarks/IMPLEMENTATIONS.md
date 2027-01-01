# Reference implementation provenance

Dark, Rust, Roc, Python, Haskell, Koka, OCaml and Node implement all 47
ARM64 regression workloads. The Darklang interpreter uses the
Dark sources through the argument and compatibility adapter. `profiles.json`
owns arguments and expected stdout for both the quick and full profiles.

Existing implementations were used where available. The table records direct
upstream adaptations; other ports translate the existing Rust/Python/OCaml
implementations in `problems/<suite>/<workload>/`, including their algorithms, constants,
checksums, and repetition counts. These are adaptations to our workload, not
reproductions of the Benchmarks Game's complete execution protocol.

| Language/workload | Upstream source | Adaptation |
|---|---|---|
| Haskell binary_trees | [Koka's Game implementation](https://github.com/koka-lang/koka/blob/046254c139ea33ce132823599f860f5395c1de21/test/bench/haskell/binarytrees.hs), Don Stewart, Roman Kashitsyn, Izaak Weiss | Keep strict tree allocation and traversal; replace parallel depth sweep with requested depth/repetition and one total. |
| Haskell quicksort | [Koka qsort](https://github.com/koka-lang/koka/blob/046254c139ea33ce132823599f860f5395c1de21/test/bench/haskell/qsort.hs) | Keep STArray sorting and median-of-three partitioning; use the shared LCG, argument convention, and weighted checksum. |
| Haskell nbody | [Game implementation mirrored by Energy-Languages](https://github.com/greensoftwarelab/Energy-Languages/blob/1356528173d6bb07fb2512037c0ed8e2279ce440/Haskell/n-body/nbody.ghc-2.ghc), Branimir Maksimovic | Keep planet constants and pointer-based integration; print truncated final energy only, free allocation, and update layout for current GHC. |
| Haskell fannkuch | [Game implementation mirrored by Energy-Languages](https://github.com/greensoftwarelab/Energy-Languages/blob/1356528173d6bb07fb2512037c0ed8e2279ce440/Haskell/fannkuch-redux/fannkuchredux.ghc-3.ghc), Louis Wasserman | Keep permutation/flip core; use one sequential worker, print maximum flips, and add modern Semigroup instance. |
| Haskell spectral_norm | [Game implementation mirrored by Energy-Languages](https://github.com/greensoftwarelab/Energy-Languages/blob/1356528173d6bb07fb2512037c0ed8e2279ce440/Haskell/spectral-norm/spectralnorm.ghc-4.ghc), Don Stewart, Gabriel Gonzalez, Ryan Trinkle, Louis Wasserman | Keep matrix products/eigenvalue accumulation; remove threading and GHC internals, parameterize iterations, and print scaled integer. |
| Koka binary_trees; Roc binary_trees | [Koka binarytrees](https://github.com/koka-lang/koka/blob/046254c139ea33ce132823599f860f5395c1de21/test/bench/koka/binarytrees.kk) | Use recursive make/check; remove task scheduling and depth sweep, supply depth/repetitions, print one count. |
| Koka tak; Haskell tak; Roc tak | [Koka tak-int](https://github.com/koka-lang/koka/blob/046254c139ea33ce132823599f860f5395c1de21/test/bench/koka/tak-int.kk) | Keep recursive Takeuchi function; parameterize arguments and repetitions. |
| Roc quicksort | [Roc Quicksort module](https://github.com/roc-lang/roc/blob/d73ea109cc21442da01387c1e5e911607c74692d/crates/cli/tests/benchmarks/Quicksort.roc) | Keep upstream sorting module; add the shared LCG and checksum. |
| Roc nqueen | [Roc n_queens](https://github.com/roc-lang/roc/blob/d73ea109cc21442da01387c1e5e911607c74692d/crates/cli/tests/benchmarks/n_queens.roc) | Keep list-based search; replace stdin host with argument/stdout platform. |

Koka-derived code is covered by [Apache-2.0](licenses/Koka-Apache-2.0.txt),
copyright Microsoft Research and Daan Leijen. Roc-derived code is covered by
[UPL-1.0](licenses/Roc-UPL-1.0.txt), copyright Richard Feldman and subsequent Roc
authors. The Energy-Languages mirror provides an
[MIT notice](licenses/Energy-Languages-MIT.txt); Game contributor attribution is
retained in the Haskell sources.

## Regression workloads

The following 18 programs run in both ARM64 regression profiles.
See [instruction counts](RESULTS.md) or run `./benchmarks/bench status`.
All 18 enter the Dark regression checks and audited Dark/Rust averages.
The additional language comparisons remain informational.
Each program handles one input per invocation. All languages share the
input parameters, transformations and expected output. The Rust drivers
use locked Cargo dependencies for Dissimilar, JQL, Pulldown Cmark and three library
operations. The other Rust programs build with `rustc` alone. Python supplies
an independent output check, including `difflib` for the controlled document
edits and `OrderedDict` for cache recency.

Node uses `Buffer` and `JSON.parse`. Haskell, OCaml and Koka implement the
padded Base64 operations and parse the measured JSON grammars directly.
Haskell uses Parsec. These parsers cover the generated inputs, including
the two coordinate field orders. They are not general JSON implementations.
The four additional document diff ports retain edit paths during a forward
Myers search and combine small equalities before rendering. For example,
the dot between two single-letter replacements joins them into one change.
The OCaml A* port uses the priority queue added in OCaml 5.4. Use OCaml
5.4.0 to reproduce the ARM64 measurements. On this target the Collatz
executable built with 5.5.2 crashed under Valgrind 3.26.0.

The Roc programs target [Roc d73ea10](https://github.com/roc-lang/roc/commit/d73ea109cc21442da01387c1e5e911607c74692d)
with [basic-cli 0.20.0](https://github.com/roc-lang/basic-cli/releases/tag/0.20.0).
The typed decoder and JQL use [roc-json 0.13.0](https://github.com/lukewilliamboswell/roc-json/releases/tag/0.13.0).
JQL also uses [roc-json-value 0.0.2](https://github.com/Enkidatron/roc-json-value/releases/tag/0.0.2)
for dynamic values. Each source pins its dependencies by content hash.

### Search, CSV analytics and CSS minification

These original programs exercise workflows from the Rust benchmarks linked
below. All ports implement the same bounded operations. The Rust ports use
the standard library. The results measure these ports, without the upstream
engines or their additional features. Both Dark and Rust use sorted posting-list
merges for search, a hash join for CSV analytics, and adjacent-rule merging for
CSS. The [pair audits](PARITY.json) record their representation differences.

The [input loader](infrastructure/application_inputs.py) prepares the text
once outside Cachegrind. Each program receives the same bytes via argv and
processes them once. The figures include parsing, computation and output.

| Application | Quick / full | Work per invocation |
|---|---|---|
| [Search engine](problems/apps/search_engine/) | 16 / 120 documents | Build a single-threaded inverted index as in [Tantivy's indexing benchmark](https://github.com/quickwit-oss/tantivy/blob/757207b0dd169741c081e50e376c0efc62a85874/benches/index-bench.rs), then run nine Boolean queries. Print the match count and top five document IDs and scores per query. |
| [CSV analytics](problems/apps/csv_analytics/) | 64 / 128 requests | Join synthetic 311 requests to ten service targets and pivot by borough and agency, inspired by [qsv's join and pivot workloads](https://github.com/dathere/qsv/blob/db77dec489d4e66a2999f7f8ea02d653d275ea39/scripts/benchmarks.sh). Print sorted groups with pending, on-time and late counts and total elapsed hours. |
| [CSS minification](problems/apps/css_minify/) | 18 / 32 rules | Parse, optimize and serialize a stylesheet as in [Lightning CSS's transform benchmark](https://github.com/parcel-bundler/lightningcss/blob/1e7ccaad1b313978f4a2aad444447692dfd0158f/benches/transform.rs). Print the final rule count and a rolling checksum over every byte. |

The [frozen corpus](problems/apps/search_engine/input.txt) pairs headings and
paragraphs from [the compiler docs at cab8deefc](https://github.com/darklang/compiler/tree/cab8deefcd7b51a9972b67f225dd1c1fa3623904/docs).
Each line has two tab-separated fields of space-separated ASCII words. The index
lowercases words and counts title occurrences three times and body occurrences
once. Multiply each term's count by `floor(10000 / (1 + document frequency))`.
Spaces intersect terms, a leading minus on a subsequent term excludes matches,
and a vertical bar unions clauses. Add matching scores and break ties by lower
zero-based document ID. For example, `compiler -test` excludes every document
containing `test`.

CSV records fit on one line and support quoted commas and doubled quotes.
Unmatched requests drop out of the join. A blank duration means pending and
a duration equal to the target counts as on time.

The stylesheet uses flat rules, optional comments between rules, selector
lists and simple declarations. It excludes strings, nested rules and at-rules.
The optimizer removes spaces around child combinators, shortens hex colors,
zero pixel lengths and four-sided spacing, then combines adjacent rules with
identical declarations. For example, `a { color: #AABBCC } b { color: #abc }`
becomes `a,b{color:#abc}`.

### Source statistics, Python linting, JavaScript minification and SVG rendering

These four original applications model parts of the upstream workflows below.
The Rust implementations use the standard library. All languages process
the same generated ASCII input once, including parsing. The runner constructs
the input before measurement. The counts measure these implementations alone.

| Application | Quick / full | Work per invocation |
|---|---|---|
| [Source statistics](problems/apps/source_stats/) | 15 / 30 files | Classify source lines by language as in [Tokei](https://github.com/XAMPPRocky/tokei/blob/c14f744716272fadeb27a74443cdffa0af35f82f/benchmark.sh). Print file, code, comment and blank counts by language. |
| [Python linting](problems/apps/python_lint/) | 15 / 20 functions | Resolve names in a module and report four diagnostics inspired by [Ruff](https://github.com/astral-sh/ruff/blob/966b71f24aff954519d73d7147be9f4369ce1560/crates/ruff_benchmark/README.md). |
| [JavaScript minification](problems/apps/js_minify/) | 12 / 24 functions | Tokenize, fold constants, rename bindings and emit compact source as in [Oxc’s pipeline](https://github.com/oxc-project/oxc/blob/df455252c2fa9a51fa1f7961df8317cbaa2e9542/tasks/benchmark/benches/pipeline.rs). Print byte length and checksum. |
| [SVG rendering](problems/apps/svg_render/) | 24 / 48 shapes | Parse the scene and rasterize it into 128 × 96 pixels, inspired by [rustc-perf’s resvg workload](https://github.com/rust-lang/rustc-perf/blob/4d654bd749c2fda8fc609bec612696c5eadd2dee/collector/runtime-benchmarks/svg/src/main.rs). Print covered pixel count and checksum. |

Source statistics reads paths and lines from a packed tree of Rust, JavaScript
and Python files. Quoted strings fit on one line and may contain escapes.
Block comments can span lines without nesting. Code takes priority on a mixed
line, so `let s = "/*"; // text` counts as code.

The linter handles imports and flat functions with single assignments,
arithmetic and returns. Each reference looks up local names before imports.
Undefined names (F821) appear on use. Unused parameters (ARG001), locals
(F841) and imports (F401) appear in declaration order when their scope closes.

The minifier handles straight-line functions with one statement per line,
double-quoted strings, line comments, addition and multiplication. It replaces
`const factor = 2 * 3;` with `6` at each use. Parameters and remaining locals
take single-letter names starting at `a` in each function.

The renderer clips opaque rectangles and circles with integer coordinates and
six-digit RGB fills. It selects shapes by row, then samples each pixel center
in reverse paint order. The first hit wins. Transparent pixels count as zero
and covered pixels as `2^24 + RGB`, distinguishing opaque black from background.
Both checksums start at zero and use `(131 * hash + value) mod 1000000007`
over emitted bytes or row-major pixels.

### Document processing with Rust crates

The next three applications take generated documents through to final output. Each
prints a rolling checksum over every output byte. The Dark and Roc ports cover the
input languages below. The Rust drivers run the published crates. The audit
covers the grammar and work exercised by the measured documents.

| Application | Input and output | Scope |
|---|---|---|
| [dissimilar](problems/apps/dissimilar/) | Compare two revisions with substitutions, deletions and insertions. Render unchanged text and inline `del` and `ins` spans. | Adapted from [Dissimilar 1.0.11](https://docs.rs/dissimilar/1.0.11/dissimilar/) under [Apache 2.0](licenses/Dissimilar-Apache-2.0.txt). Dark and Roc use ASCII offsets, bidirectional Myers search, adjacent edit merging and small-equality cleanup. All ports turn `X.Y` → `A.B` into `<del>X.Y</del><ins>A.B</ins>`. The crate supports additional Unicode boundary and overlap rules. |
| [jql](problems/apps/jql/) | Parse repository records, evaluate the query supplied in argv and serialize the result. The full query returns separate owner and repository name arrays. | [JQL runner 9.0.6](https://docs.rs/jql-runner/9.0.6/jql_runner/) executes the groups serially. Dark and Roc support quoted keys, array pipes and comma-separated groups for these inputs. Keep groups below eight to stay on the serial path. |
| [pulldown_cmark](problems/apps/pulldown_cmark/) | Convert Markdown release notes into HTML, including escaped code, ampersands and a Unicode check mark. | Based on [Pulldown-cmark's combined parse and render benchmark](https://github.com/pulldown-cmark/pulldown-cmark/blob/a9dc6d93641238c5256e6e7a6a6ed072483c6e5e/bench/benches/html_rendering.rs). Rust uses 0.13.0. Dark and Roc handle the generated headings, paragraphs, tight lists and flat strong, code and link spans. |

### Components and games

| Component or game | Origin and workload |
|---|---|
| `astar` | Adapt the [pathfinding grid cases](https://github.com/evenfurther/pathfinding/blob/2694c0f4298856fb3458011b56bc39c7187ffc5e/benches/iai_algos.rs) to alternating wall openings. Search two distinct grids with Manhattan distance and a binary heap with row-major tie breaking. The full ARM64 input yields `114 unreachable` for the open and sealed walls. |
| `constant_fold` | [Roc c_fold](https://github.com/roc-lang/roc/blob/d73ea109cc21442da01387c1e5e911607c74692d/crates/cli/tests/benchmarks/c_fold.roc) generates only additions, constants and variables. Reassociate, fold, verify equal evaluations and include the remaining leaf count in the result. Keep the depth bounded because reassociation creates a long right spine. |
| `lru` | Use the [Programming Language Benchmarks key streams](https://github.com/hanabi1224/Programming-Language-Benchmarks/blob/ad18b203dd1769724f4eea94fc3ac1e99f6593e0/bench/algorithm/lru/1.rs) with links stored by key. Each iteration inserts or promotes a key, then probes another. Print hits and misses. [MIT notice](licenses/Programming-Language-Benchmarks-MIT.txt). |
| `words_trie` | Adapt [Morphic's word index](https://github.com/morphic-lang/morphic/blob/da679c49a33655f2562c58d7d8314659b81dea0c/samples/rust_samples/bench_words_trie.rs) to generated words. Traverse the low nibble first and checksum exact frequencies including a miss. [MIT notice](licenses/Morphic-MIT.txt). |
| `deriv` | Apply [Roc deriv](https://github.com/roc-lang/roc/blob/d73ea109cc21442da01387c1e5e911607c74692d/crates/cli/tests/benchmarks/deriv.roc) to a single variable raised to itself. Preserve the simplifying constructors and count leaves after the last derivative. Both Roc adaptations use the [Roc license](licenses/Roc-UPL-1.0.txt). |

### Library microbenchmarks

The `base64_encode` and `base64_decode` microbenchmarks prepare matching padded
vectors, encode or decode once, verify the complete result and print the raw
byte count. Dark calls its standard library and Rust uses the standard padded
engine in base64 0.22.1. Roc implements padded RFC 4648 directly for these
inputs, so these rows also compare codec implementations.

`json_decode` adapts [Kostya's typed coordinate workload](https://github.com/kostya/benchmarks/blob/83852b246c4f6342ba676d3f2eabc21c3089ef18/json/json.rs/src/json_struct.rs)
([MIT notice](licenses/Kostya-MIT.txt)) with alternating field order and a
weighted sum over three axes. The full ARM64 input decodes 12 points once and prints
`222`. The audited library ratios include differences in chunking, parsing and
validation.

## Comparison limits

Exact stdout validation is required for every recorded measurement. The
Darklang/Rust audits also review the work that produces the output, including
the measured input grammar and which processing stages run. Ratios for the
other ports are informational until reviewed in `REFERENCE-PARITY.json`.

In particular, Roc's upstream quicksort partitions an array-like list using a
last-element pivot, while Rust uses middle-pivot filtering. Haskell quicksort
retains the upstream mutable-array implementation and median-of-three pivot. Roc's upstream
n-queens constructs lists of solutions, while Rust searches bitmasks and counts
solutions. Haskell fannkuch retains the Game's permutation/flip machinery.
Koka uses its standard arbitrary-precision integers for most workloads;
Merkle hashes explicitly wrap at 64 bits. Haskell uses strictness and explicit
IO repetitions to avoid sharing results across repeated runs, with
`-fno-full-laziness` recorded in build flags. The combined
`-fno-full-laziness -fno-cse` flags triggered a GHC 9.10.3 optimization bug
(wrong FFT output and a `SpecConstr` runtime error in the template renderer);
the ports validate with `-fno-full-laziness` alone. Data-structure and
optimization differences need human review before marking parity comparable.

## Validated toolchains

The new native ports were validated against GHC 9.10.3, Koka 3.2.9 (C target),
and Roc nightly 2025-09-09 (`d73ea10`) with basic-cli 0.20.0. The basic-cli
platform URL in each source is content-addressed. Roc downloads that platform
on its first build; prepare the cache before an offline refresh. Sources use
that Roc generation's syntax. The adapter recognizes both legacy and newer
compiler flag interfaces, but a compiler syntax migration may still require
source changes. A failed build preserves the previous snapshot.

## Eight application and string workloads

The FFT, Huffman, Myers diff, raytracer, regex-lite, string equality,
TinyTemplate, and Warden ports adapt the existing repository Rust and Dark
implementations. These are custom parameterized workloads, not Benchmarks Game
programs. Upstream searches did not locate compatible application ports that
preserved these inputs and checksums. The recursive FFT is radix-2
Cooley–Tukey; Python uses native complex numbers, OCaml and Haskell their
standard complex types, and Node, Roc, and Koka explicit complex values.

Python Huffman uses `heapq` and `Counter`; the other ports use deterministic
sorted queues and explicit trees. All retain weight/minimum-symbol tie-breaking,
MSB-first bit encoding, actual decoding, and roundtrip validation. Myers ports
retain the complete frontier trace checksum, including every endpoint in the
final layer: Python/Node use maps, OCaml/Haskell ordered integer maps, and
Roc/Koka indexed frontiers. Raytracer ports retain double precision, the fixed
sphere scene, intersection/shadow tests, and pixel quantization.

Python/Node regex ports use their standard regex engines with matching anchored
at each byte position (all workload text is ASCII). OCaml/Haskell/Roc/Koka
parse the small grammar into terms and search valid repetition endpoints.
These implementation differences are informational until parity review.
Warden ports lex once and recursively parse/evaluate each statement for every
iteration; they do not precompute an AST or replace evaluation with a formula.
String equality uses the language's standard equality operation for all ten
cases per round; compiler optimizations and representations can differ.

The six new TinyTemplate ports implement the grammar exercised by this workload
as a parsed AST and template/formatter registry: comments, substitutions,
conditionals, loops and metadata, scoped `with`, template calls, whitespace
trimming, HTML escaping, currency, and unescaped formatting. They are workload
ports, not complete replacements for the vendored Rust TinyTemplate 1.2.1 crate
or its full API, error diagnostics, and JSON formatting semantics. Templates
are parsed and report data built once; rendering and checksum run per iteration.
Python/Node use dictionaries/objects, OCaml buffers and associations,
Haskell immutable maps, Roc dictionaries, and Koka algebraic values and lists.

The interpreter adapter targets Darklang CLI v0.0.112 (`alpha-1e8e434`).
It passes the same command-line arguments as the compiled programs and
uses a private copy of the prepared runtime for each process. The instruction
counts include CLI startup and script parsing. The adapter source contributes
to measurement identity, so changing it invalidates stored interpreter counts.
