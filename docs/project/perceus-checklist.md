# Remaining in-place mutation work

Implemented ownership analysis, variant selection, lowering and list storage
reuse are described in [compiler-selected list arrays](../compiler/runtime/list-array-reuse.md).
The [optimization catalog](../compiler/optimizations/catalog.md) owns retained
record and sum reuse constraints. Complete the following work before claiming
general reuse across calls and recursive functions.

- [ ] **Add general constructor reuse.** Safely dismantle old values and reuse
  suitable storage for new constructors. Specialize destruction and release
  child references correctly, extending reuse to records and other supported
  data. Fixed-layout record reuse now accepts immediate and non-observable
  `String`, `Blob`, or `BigInt` leaves plus tuples, lists, and dictionaries built
  recursively from them. Nominal records join that set when the registry and
  concrete generic arguments prove every nested field safe, including regular
  recursive records through typed release-plan back-edges. It retains
  replacement children, releases displaced children with their complete
  recursive release plans in field order, and then overwrites the block.
  Boxed sums preserve instantiated type and variant payload
  metadata through ANF and reuse the same two-word block with source-layout
  cleanup before target-layout stores. Complete sum metadata admits safe nested
  and regular recursive payloads through typed release-plan back-edges.
  Record constructors, updates and boxed sums can reuse storage in nested
  branches and after shared joins. Every incoming path must supply a unique
  block of the same instantiated type and width. A saved parent or borrowed
  field that survives the write prevents reuse. Streams and containers holding
  them remain excluded. Direct calls can transfer a record or boxed sum to
  an update helper, including through recursive accumulators. The helper
  copies a shared input. Local calls can omit the count check for one proven
  private block and propagate fresh results through recursive updates.
  When a match or join leaves different payload layouts possible, reuse
  selects cleanup with up to three tests of the old tag. A common layout
  needs no dispatch. Remaining work includes more complex cleanup choices,
  multiple private inputs, separately compiled uniqueness proofs,
  type-growing record or sum cycles and closures.
- [ ] **Support managed elements and observable destruction.** Extend reuse to
  collections containing managed values and broader function bodies. Track
  destruction effects so cleanup preserves Stream finalizers and other
  observable actions.
- [ ] **Improve growing collections and recursive construction.** Add builders,
  capacity growth, additional constructors, and profitable large-buffer pooling.
  Combine reuse with suitable tail-recursion-modulo-constructor transformations
  to avoid intermediate allocations and unnecessary stack growth.
- [ ] **Make optimization decisions profitable.** Account for allocations,
  copying, conversions, runtime checks, code size, and compilation cost. Extend
  eligibility to more operations and callbacks as their contracts become
  expressible and verifiable.
- [ ] **Complete validation and rollout.** At every slice, use focused E2E
  tests before language behavior changes, independent ownership verification,
  alias and recursion tests, leak checks, and destruction-order tests. Validate
  each native architecture on appropriate hosts, and require the full
  parent-relative benchmark gate plus targeted allocation and wall-time
  measurements for performance-changing slices. Follow the
  [verification policy](../contributing/verification.md).

Completion means ordinary programs automatically benefit from safe storage
reuse across calls and recursion, with correct fallbacks for sharing and
unsupported cases, bounded compilation costs, and demonstrated performance
improvements.

## After Perceus

Keep the [current mix of skew lists and vectors](../compiler/runtime/lists.md)
throughout the Perceus work.

- [ ] **Compare list representations.** With the same ownership optimizations
  enabled, compare the current implementation with radix vectors for all
  lists, Roc-style contiguous copy-on-write arrays, and other candidates.
  Benchmark prepend, head/tail traversal, slicing, indexed updates and
  concatenation on both exclusive and shared inputs. Include repeated prepends
  to the same retained version. Measure allocations, bytes copied, peak live
  memory and runtime, and check worst-case operation bounds before deciding
  whether to change the representation.
