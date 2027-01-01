# Reference Counting

Dark uses reference counting for compiler-managed heap values. The
implementation is still being unified around representation shapes, but the old
"only tuples and records are managed" model is no longer accurate.

Current ownership behavior is defined by the implementation and focused E2E
coverage; this document records the supported representation contracts.

## Runtime Shapes

The compiler currently has these managed or partially managed runtime shapes:

| Shape | Representation | Current ownership behavior |
|---|---|---|
| Fixed blocks | `[payload fields][refcount:8]` | Generic root retain/release; managed field release for many tuple, record, sum, and closure-capture shapes |
| Boxed sums | fixed block with tag/payload | Root RC; payload release for strings, Blobs, lists, dicts, closures, tuples, records, and selected nested sums |
| Tagged lists | Direct-payload skew RAL nodes allocated through raw memory | Root and iterative node RC helpers with shape-driven `RcReleasePlan` cleanup for direct generic fixed-block and boxed-sum payloads |
| Dicts | tagged HAMT root with refcounted raw HAMT nodes | Path-copy structural sharing; `RawSlotInit<T>` edge retains; recursive node/key/value release when node RC reaches zero |
| Dynamic strings | `[refcount:8][length:8][data][padding]` | Scoped RC, field retain/release, borrowed projection retain, literal sentinel skip |
| Dynamic Blob | `[refcount:8][length:8][data][padding]` | Scoped RC, constructor/transform coverage, container retains/releases, and initial parity with strings |
| Closures | `[func_ptr][captures...][refcount:8]` | Closure root RC and recursive capture release for the covered capture shapes |
| Streams | `[lifecycle][step closure][disposer closure][refcount:8]` | Stream-specific root RC; last release performs idempotent close, releases producer state/captures, and reuses the shell |
| Raw pointers | raw addresses | Unmanaged except for the internal 8-byte producer-state cell, whose explicit `RawFree` balances accounting and reuses its size class |
| Compiler-owned array mappings | private mapping-size prefix followed by the internal array layout | Verified closed-region ownership; explicit `MappedFree` unmaps large buffers, while small arrays retain fixed-block RC cleanup |

Primitive scalars are immediate and do not participate in RC.

`RawSlotInit<T>` is the copied-edge operation. During RC insertion, a fresh
owned value whose first owning use is a raw slot and whose aliases are dead
afterward transfers that edge instead; the pass lowers the move to a
non-retaining `RawWriteWord` and removes the producer's pending release.
When the next word store initializes the same slot, lowering can omit the
intermediate zero write after a take. The displaced value still receives
its release.

## Ownership Insertion

`src/passes/anf/ownership/RcSSAContractVerification.ml` verifies ownership
contracts. `src/passes/anf/ownership/RcSSARefCountInsertion.ml` inserts retains
and releases after SSA construction and escape analysis.

The `passes/anf/ownership/` modules separate type facts, return/alias analysis,
shape planning, cleanup placement, and expression insertion. Shared shapes and
release plans live in `src/memory/MemoryModel.ml`; classification and plan building
live in `src/memory/MemoryPlanning.ml`, and stable keys in
`src/memory/ReleasePlanFingerprint.ml`. None of these memory modules depends on ANF.

Important current rules:

- calls are treated as returning owned values
- owned temporaries are released at scope exit unless returned or otherwise
  retained
- local aliases and projections are treated as borrowed
- returned borrowed managed values, including container fields and covered sum
  payload projections, are retained before cleanup
- borrowed tuple projections from owned local parents are retained before
  self-recursive or self-tail calls when the parent will be cleaned up,
  including alias chains introduced by pattern lowering
- closure-producing `Stdlib.List.__mapHelper` specializations treat the source
  and accumulator parameters as owned helper state; callers retain the borrowed
  source before entering those helpers, helper recursion releases replaced
  owned roots before self tail calls, typed raw-slot initialization retains closure payloads
  written into list leaves, and callers release immediate closure-call results
  after the retaining store
- general optimizations treat RC operations as side effects
- cleanup is preserved before tail calls

The pass now routes its ownership-sensitive decisions through `RcShape` helpers:
automatic binding release, borrowed-return retain, alias root preservation,
ownership-transfer root detection, and retain/release operation selection all
use representation shape rather than ad hoc source-type predicates. Local
expression predicates still decide whether a binding is owned or borrowed.

## Known reference counts

After MIR constant propagation, `MIRKnownCounts` tracks owners of fresh
fixed blocks and concatenated strings. A callee can promise a fresh result
when every exit returns an unexposed allocation of the same kind and size.
Prepared libraries carry that fact in the versioned function summary.
A borrowed argument can have other owners, and a constant string can be
immortal. Neither starts with an assumed count of one.

For example, the ray tracer's intersection function returns a fresh
`Option<Float>` on every path. The caller can recycle the box directly at
its last release. This requires an exact count of one and a release plan
with no managed fields on any variant. An alternative carrying a string
still requires the ordinary variant cleanup.

The pass combines changes up to the first use that could observe the count
or the end of the basic block. For example, putting the same fresh string in
three owning fields can publish a count of three with one store. For a fixed
block allocated in the same block, the allocator can initialize the count
directly. Paths that disagree on the count of the same allocation retain a
lower bound. A decrement from at least two cannot trigger destruction.

For private fixed blocks the pass also follows owning fields through the
release plan. If a triple holds the same point three times, dropping it
consumes three edges to one allocation. The compiler can omit both trailing
count words and recycle each allocation once, using its actual size class.
The compiler checks individual record and tuple arguments for uses that
could expose the root or a projected pointer. It follows copies, field loads
and loop inputs backwards, rechecking callers when a recursive group's
borrowed parameters change. A function can read a ray while allocating a
separate hit result. A fresh vector returned by another function can belong
to that private ray, keeping its original count word and allocation size.
Escaping pointers, unsupported cleanup, or inconsistent incoming ownership
graphs keep the ordinary layout.

A private block can also hold shared strings, byte buffers and large integers.
The pass records the stored value at each offset and releases each managed
field when the parent dies. A literal stored directly can allocate a new
string buffer, so that case keeps the ordinary layout and field cleanup.
A field read forwarded from a fresh block retains
the original register's identity. For example, reading `triple.a.x` before
passing the triple to a scalar reader can still leave both blocks private.

Within a basic block the incoming count can remain unknown. A retain of a
managed root or buffer contributes one extra owner. A release of the same
SSA value with the same counter representation consumes that owner without
running a destructor. For example, a caller can retain a list, store it in
a tuple and release the original reference. When nothing can observe the
temporary increment, the tuple takes over the original reference directly.
A second field holding that list still needs its own owner.

The pass matches these changes after private block cleanup, including in
functions with no private allocations. Ordinary payload accesses and verified
readers preserve pending retains. An unmatched release, raw access or opaque
call ends the proof for every register because distinct arguments can alias.
An update that reads a count through a second argument must still observe
both owners.

## Backend Lowering

On ARM64, inline field releases preserve the parent when it is already in a
stable register. For example, releasing a dictionary in a boxed result held
in X20 leaves X20 available to recycle the result block. A parent held in a
scratch register still needs protection during field traversal.

Both backends walk the same release-plan dependencies to discover nested
helper requirements. The targets select the corresponding helper entry points.

Outlined destruction of fixed-layout blocks can use a shared LIR function.
It receives a block whose refcount has reached zero, releases its fields, and
recycles the block. The decrement and the collection traversal remain in the
native backends. Direct recursive fields and boxed-sum dispatch use their
native destruction paths.

ARM64 has the most complete memory support today:

- fixed-block root RC
- dynamic string/Blob RC
- tagged-list root and recursive node helpers
- list leaf payload helpers for direct roots and planned generic payloads
- dict root helpers
- closure root helpers
- recursive field release for selected fixed-block, sum, and closure-capture
  shapes, including primitive-only nested fixed-block child roots and returned
  closures with record string/Blob/list/dict-list captures

ARM64 lists and dictionaries decrement a large fixed-layout payload inline.
At zero they call the destruction entry selected by the release plan's
fingerprint. Dictionary leaves and collision entries use the same body, as
do lists and ordinary releases of that plan. Helper planning uses the
release plan to collect the nested list, dictionary, closure and stream
dependencies of that body.

x64 has active root RC support and focused unit coverage for:

- fixed-block refcount initialization
- fixed-block allocation leak accounting
- generic fixed-block retain/release
- tagged-list root and recursive node release
- dict root helpers
- dynamic string decrement after `StringConcat`
- literal string sentinel behavior
- recursive release for covered fixed-block, list, boxed-sum, and closure
  capture shapes

x64 no longer has generic RC disabled or an obvious root-helper gap. Its
remaining risk is narrower: focused helper coverage is broad, but the project
does not yet run a complete dual-backend E2E memory matrix, and some recursive
dict/HAMT key-family expansion and arbitrary shape-plan cases remain documented in
[x86-64 backend status](../backend/x64.md).

## Leak Checking

`--leak-check` reports whether leak accounting balanced by program exit. A
passing leak-check test means ownership accounting balanced for that program. It
does not always mean the memory is reusable:

- fixed-size blocks and many list/dict node sizes can be routed through free
  lists
- Stream shells and their 8-byte producer-state cells are reusable fixed-size
  allocations; last-owner release shares the explicit-close finalizer
- Linux x86-64 recycles canonical String, Blob and boxed Int buffers after their
  last managed reference is released, including values held
  in records, sums, lists, dictionaries and closures. Literals, tagged Ints and
  buffers outside the native arena never enter these free lists. Buffers through
  8 KiB use indexed size classes; larger blocks are merged, split and partly
  returned to the OS (see [x86-64 backend](../backend/x64.md)). ARM64 does the
  same through shared runtime routines (see [ARM64](../backend/arm64.md))
- arbitrary raw pointers are not automatically reclaimed
- `__raw_free_sized` explicitly releases an internal raw allocation using its
  original byte size. Linux x86-64 returns it to the indexed or large-buffer
  free list, as does ARM64. The
  unsized `__raw_free` remains the 8-byte cell operation. Network polling,
  receive, address and entropy buffers, and RSA scratch storage use sized release
- `String`/`Blob`/`Dict`/`List -> RawPtr` intrinsics expose borrowed raw views;
  `RawPtr -> String`/`Blob` and `RawPtr -> Dict`/`List` retag initialized raw
  allocations as managed values with normal RC ownership rules

Tests that need to prove allocator reuse should test reuse explicitly instead
of relying only on leak-check silence.
`small-buffer-reuse.e2e` exceeds the arena's cumulative capacity with temporary
strings, Blobs and Ints, checks the largest indexed class and mixed larger sizes, and preserves live
aliases under churn. The independent TLS peer's `--churn` mode checks repeated
fresh connections in one serving process rather than restarting between them.

## Known Gaps

The major remaining work is:

- keep future backend helper selection on direct `RcReleasePlan` consumption
  rather than rebuilding tuple/record/sum helper matrices
- extend dict/HAMT key-release helpers if new managed hashable key families are
  added; current managed hashable keys are dynamic strings and Blobs
- keep x64 and ARM64 recursive release semantics in parity as shape-plan work
  replaces helper-family special cases
- add focused coverage for any new Blob/string runtime allocation paths
- distinguish static function references from heap closures
- document or implement the deferred raw memory policy
