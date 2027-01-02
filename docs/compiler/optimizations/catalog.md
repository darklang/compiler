# Optimization Catalog

This is a compact map of retained optimization behavior. Source and focused
before/after fixtures are authoritative; generated benchmark documents own
current performance measurements. Historical trial ratios and sandbox-session
notes are intentionally omitted because they become stale and are recoverable
from Git history.

## Retained transformation index

- **Constant folding:** Float negation, absolute value, square root,
  Int64-to-Float, Float-to-Int64, Float-to-bits, Float comparisons, string
  concatenation, UInt64 comparisons, typed canonical-buffer equality, Int64
  shifts, Int64 bitwise operations, UInt64 bitwise operations, and UInt64
  arithmetic.
- **Algebraic simplification:** signed and unsigned division/modulo identities;
  integer, Float, Boolean, and string self-comparisons; bitwise and Boolean
  idempotence, absorption, complement, zero, and all-ones rules; empty string
  concatenation; double not/negation; Float absolute-value rules; identical and
  Boolean-literal branches; negated branch/comparison folding; shift identities;
  subtraction/addition identities; integer reassociation, cancellation, and
  common-factor combination; and safe Float/UInt64 multiplicative identities.
- **Strength reduction:** integer self-addition, Float multiplication by two,
  and signed/unsigned multiplication, division, and modulo by powers of two.
- **Common-subexpression and partial-redundancy elimination:** dominator-scoped
  MIR scalar reuse, path-selective scalar arithmetic completion at joins,
  effect-free direct-call reuse, barrier-aware scalar heap-load reuse through
  supported pure scalar operations, and ANF pure-value reuse with commutative
  and reversed-relational canonicalization.
- **Interprocedural and aggregate work:** uniform literal direct-parameter
  propagation, bounded scalar-literal cloning, ownership-safe tuple projection
  forwarding, projection-only scalar tuple and record replacement, unique
  fixed-layout record construction and update reuse across Float, non-observable
  buffers, structurally safe composite fields, and regular recursive nominal
  records, boxed-sum constructor reuse for structurally safe,
  regularly recursive payloads, and unused ANF binding elimination.
- **Loops and control flow:** bounded recursive-loop unrolling, tail recursion
  modulo native-width wrapping addition, recursive-left subtraction,
  multiplication, or immutable list/sum/record constructors; effect-free call
  and Float-load hoisting, affine induction reduction, factor-two counted-loop
  unrolling, same-target and redundant-successor branches, fallthrough block
  placement, and linear block merging.
- **Instruction selection and allocation:** ARM64 fused floating multiply-add
  lowering (ordinary multiply/add contraction is rejected to preserve its two
  rounding points); scalar select/conditional-move formation; ARM64 shifted and
  extended arithmetic operands, bit-clear fusion, and aligned stack-frame
  integer/Float store pairing (with frame-load pairs selected during restore);
  x64 LEA and stack-memory arithmetic formation; addition
  with a single-use negation; dead multiply-subtract and Float-copy fusion;
  ARM64 entry-parameter copy elimination; and floating-point phi coalescing.
- **Code motion and closures:** shared leading conditional-binding hoisting and
  capture-free local closure devirtualization.

## High-level SSA simplification

`src/passes/anf/SSAOptimization.ml` runs the production fixed point. It uses the
scalar rewrite and effect facts in `passes/anf/optimization/` and has focused
plain-text cases in `test/fixtures/ssa-optimization/ssa.opt`. These cover:

- literal folding for float negation, absolute value, square root,
  Int64/Float conversions, Float bit conversion and comparison, string
  concatenation, typed `CanonicalBufferEq`, and UInt64 arithmetic, comparison,
  shifts, and bitwise work;
- integer, UInt64, Float, Boolean, bitwise, shift, negation, comparison, and
  empty-string identities;
- conditional simplification, inverted Boolean returns, and safe
  multiplication/division strength reduction;
- common-subexpression reuse through a dedicated, exhaustive value key for
  conditional values, tuple projections, non-owning non-Float scalar record
  projections, scalar conversions, Float unary operations, commutative
  operations, and reversed relational comparisons;
- ownership-safe local tuple projection forwarding and unused-binding
  elimination;
- direct checked list and string byte indexing when an Int64 index was
  temporarily converted, including bounds-only and guarded byte-payload
  uses; and
- capture-free local closure devirtualization.

Direct matches that return a dictionary lookup's value or a scalar literal
use a checked defaulted lookup for keys that need no structural validation
or diagnostic renderer. The helper shares its bitmap membership and packed
index calculation and carries the remaining hash through each edge.

A defaulted lookup immediately feeding `Dict.set` on the same local
dictionary and key can share the hash and descent. For example, an Int64
counter update computes `old + delta` at the insertion point and copies the
path on return. A collision bucket still uses its ordinary lookup and
replacement routines. Managed payloads keep the separate operations so
consuming updates remain available.

Consuming SSA workers also carry dictionaries whose keys and values have
unobservable destruction. This includes accumulators passed through a known
fold callback and dictionaries projected from a record or tuple. When a
projected collection is the last live use of its owner, the caller retains
the field and releases its owner before the uniqueness-checked update. A
shared owner or a live borrowed replacement keeps the copying path available.
Deletion checks exclusivity at each internal node. It can replace an
existing child slot or move the surviving slots into a smaller node.

`SSAListCursors` replaces non-escaping tails in recursive cons walks with
an index and an element count. A worker retains access to the original
list while reading its elements. The same rewrite applies to prepared
standard-library scans over strings and characters. For example, `String.join` can size
and copy up to 1,024 pieces without constructing and releasing temporary
list tails. The copy also checks NFC boundaries at nonempty piece starts
so joins with safe boundaries can skip the normalization scan. A string
scanner can carry its remaining byte offset through a helper returning a
pair of text and suffix. Projection-only match tuples can carry that cursor.
Equality with an ASCII character reads a byte only when the cursor span is
one byte, preserving CRLF and multi-codepoint graphemes.

When a loop builds a reversed list of characters by converting each byte
to a Unicode scalar, `AsciiRangeCopy` checks that the reader returns the
unmodified byte and the loop consumes one byte per step. The check accepts
either operand order for the end comparison and the increment. It follows
bindings along the chain of unary conversions, so naming the byte or
reversed characters preserves the fast path. With an empty
accumulator and an in-bounds ASCII range, it copies the range directly.
The original loop handles all other inputs. For example, the UTF-8 bytes
of `é` become the two scalars `Ã©` in this loop.

SSA fuses a single-use `List.reverse` feeding `String.fromList` by sizing
one buffer and filling it backwards. Each grapheme retains its internal
byte order. The result is normalized because reversal can bring a base
character and a combining mark together.

A single-use reverse feeding an integer
worker starts its cursor at the far end, independently for each input of
a zip. A long scan of one integer or Float64 vector keeps a borrowed leaf
across adjacent reads and descends again at the leaf boundary. Fused
integer reversals can walk the same leaves backwards. Other long inputs
and escaping tails use the persistent traversal. The short-left path in
`List.concat` traverses the left side backwards directly. A cursor can also
materialize its unvisited Int64 suffix once when it returns the suffix
directly or alongside an accumulator. The suffix skips complete skew
digits before rebuilding the boundary.

A single-use binding can connect a producer to its consumer when the
intervening arguments are inert reads. For example, a fold can consume a
named `String.split` result through a local alias or a named initial value.
If the fold callback also uses the split result, the list stays live.

A single-use `String.toList` feeding a recursive cons walk can use a
grapheme cursor. It advances across the same byte boundaries as
`String.toList`, including CRLF and multi-codepoint graphemes. A consumer
that tests list length gets one initial grapheme count, updated as it advances.
A walk that needs the list itself still uses the original call.

Source-based high-level fixtures in `test/fixtures/optimization/ssa.opt` also
run the production SSA pipeline, including ownership insertion, with inlining
disabled to preserve fixture function boundaries. Accumulator helper
generation rewrites recursive SSA returns before general optimization.

Floating-point rewrites retain NaN, signed-zero, rounding, overflow, and
evaluation-order restrictions. Managed-value forwarding retains ownership
restrictions. Allocations, mutable-memory observations, managed and Float
record projections, calls, and ownership operations are not merged. Focused
negative fixtures are part of each transformation's contract.

## Character lists and string scans

Before closure lifting, `CharacterLists` recognizes the checked identities of
`String.fromList([c])` and `List.map(chars, String.fromChar)`. Both can share
the grapheme buffers. The latter can also share the immutable list nodes.
The same pass recognizes `String.fromList(List.reverse(chars))` early so
the scanner analysis can see where a run finishes. Other callers use the
same normalized reverse copy as the SSA optimization. Normalizing the
completed buffer also handles decomposed text within a single grapheme.

`SpecializeStringWalks` looks for recursive scans starting with
`scan(String.toList(input), [], ...)`. The worker carries the source, the
position of the unread suffix and the start of the accumulated run. Each
recursive step must reset the run or extend it with the consumed characters
in order. For example, after consuming `abc` in `abc:def`, finishing the
reversed accumulator copies the range [0, 3). A helper can return its next
position when its caller immediately resumes the scan. A scan that replaces
`::` with `:` cannot use this representation.

The worker requires single-byte graphemes. Non-ASCII input and carriage
returns use the original functions, including the CR LF grapheme rule.
Ordinary ASCII `String.toList` builds the list backwards and groups CR LF.
For matches against one-byte character literals, lowering shares the byte
and length tests across alternatives. A multi-byte grapheme beginning with
the same byte still reaches the remaining alternatives.

## Direct-call specialization

`src/passes/anf/SSADirectCallSpecialization.ml` specializes internal calls when
the callee identity and argument values are statically known. Uniform
parameters are removed, while differing values create bounded clones selected
by estimated argument-setup savings. Facts cover scalar and text literals,
Char and DateTime immediates, nullary constructor tags, Int128 and UInt128 word
constructions, and tuples or records of at most three literal fields. Exact
construction values are rematerialized in the cloned SSA entry block. The
matching unused caller construction is removed.

Calls through an explicit function reference become direct before analysis.
The original function remains as a fallback, with limits of four clones per
function and sixteen per program. Address-taken functions, closures, larger or
dynamic aggregates, and non-exact ranges remain excluded. End-to-end cases
cover recursive signatures, managed literals, and aggregate arguments.

## Higher-order specialization

`src/passes/anf/SSAHigherOrderSpecialization.ml` propagates statically known
callable identities through local aliases, equal branch values and joins, and
function returns. At a direct helper call, one clone specializes every eligible
known functional argument together. Captured fields become ordinary parameters;
static function references call their target directly without allocating a
closure. The original helper remains available for dynamic call sites.
A known callback can also pass through a chain of direct helpers, including
recursive cycles and arguments forwarded into several positions. Specialization
checks the entire forwarding graph for invocation-only uses and charges the
shared pair budget for all clones needed by an entry. The target size
estimate credits an accumulator shared by the helper and callback, with
additional credit for recursive forwarding. When several candidates compete
for the same budget, avoiding a dictionary path copy and transferring list
state in a single helper take priority.

## Escape analysis and scalar replacement

`src/passes/anf/SSAEscapeAnalysis.ml` removes fixed-layout tuple, record, and boxed
sum allocations whose fields are immediate scalar values, including Float64,
and whose complete SSA use set consists only of projections, local aliases,
and representation-only constructor sources. Escaping constructors retain
their own allocation even when an eligible source allocation is removed.

A direct call can also expose a fresh box to scalar replacement. If each
return constructs a sum with a scalar payload and the caller only inspects
the result locally, the inliner can use the projected aggregate size and
call-site limits. For example, matching the first positive root returned
as `Option<Float>` can pass the tag and distance directly to the match.
The existing continuation budget bounds code copied across returns.

Prepared libraries also export small branching producers when the only
allocations are scalar result boxes and calls target simple leaf templates.
This lets a caller unwrap `Int64.fromFloat64` without allocating a result
box. The error branch can carry an enum encoded as an integer literal.
A returned or stored result still needs its ordinary representation.

When every incoming edge supplies a known scalar tuple or record to a
projection-only join, SSA passes its fields as separate block arguments.
A self-tail-recursive function can also carry a tuple or record as separate
[loop parameters](self-recursion.md#aggregate-parameters), including lists
whose elements have non-observable destruction.

A known List fold with a tuple of two to four immediate fields can instead keep
one private set of scalar slots shared with its tree and vector workers. The
SSA proof follows the current state across branches and calls. Every read,
forwarded argument and returned value must still refer to that state. The outer
entry owns the slots, copies in the initial fields and constructs the result.
The skew-tree fold handles a three-node digit without recursing for its
two leaves. Callback order remains root, left, then right.

After scalar replacement, a remaining uniquely owned record may transfer its
fixed block to a compatible constructor or update. Eligible layouts contain
immediate fields, non-observable `String`, `Blob`, and `BigInt` buffers, or tuples, lists,
and dictionaries recursively composed from those leaves. Nominal records are
admitted when registry metadata and concrete generic substitution prove every
nested field safe. Regular recursive cycles use a typed release-plan back-edge.
Replacement children are retained before displaced children are released with
their recursive plans and the block is overwritten. Boxed sums carry their
instantiated nominal type and both variant payload layouts through ANF, so
a compatible constructor can perform the same ordered transfer. Complete
sum metadata admits safe nested and regular recursive sums through typed
release-plan back-edges. Streams, containers holding them, closures and type-growing
record or sum cycles remain ineligible.

For example, after constructing `pair`, the expression
`if change then { pair with value = n + 1s64 } else pair` can overwrite
the block in the first arm. The other arm returns the original. Each arm has
its own ownership proof, which ends if the parent escapes through a call,
capture, storage or raw operation.

When both arms construct fresh records of the same layout, SSA can also
update the selected block after the arms rejoin. For example, given
`let chosen = if flag then Box { count = a } else Box { count = b }`,
a later `{ chosen with count = chosen.count + 1s64 }` can overwrite the
selected box. Each incoming edge must either transfer its unique
block to the same parameter or preserve the same original owner through
the join. A second transfer or a surviving copy of a transferred value
prevents reuse. Boxed sums must agree on the payload layout to release.
An unresolved backedge cannot establish ownership on its own.

Borrowed fields follow their block arguments. A borrow from any incoming
path that remains live after the write prevents overwriting the parent.
For example, saving `chosen.items` on one arm and returning it beside
the new record preserves the old list. The `branch-constructor` and
`constructor-join` fixtures cover heap limits, saved parents and projected
fields. The stream cases also check when disposal occurs.

A direct call can also transfer a dying record to a consuming version of a
helper. For example, in `loop(n - 1s64, advance(state, n))`, ownership demand
from an update in `advance` can propagate back through the recursive loop.
The helper checks the record's trailing reference count immediately before
the write. A count of one permits reuse after the local alias and borrow
checks above. If a history list also owns the record, the helper allocates
the result and releases its reference to the old record. The history still
sees the original fields.

After reference-count insertion, a call can skip this test when the
compiler proves that the caller transfers a private record. In the example
above, a fresh initial `state` can enter a private loop. If every return
from `advance` supplies a new or recycled block, the recursive call can
stay in that loop. A return of the original argument without an update
does not establish this guarantee for a shared input.

The proof covers only the outer record. Reading a field preserves the
proof. A retain, capture or unknown use ends it. At a join every incoming
path must provide the record exclusively, and an edge cannot move one
record twice. The compiler emits private entries only for local calls that
reach a removable test. A shared input still takes the checked entry.
Leak-check builds keep the test and fail if a private write would have
taken the copy arm. The `record-exclusive` fixture exercises mixed joins
and a shared result from a zero-iteration loop.

The same call and loop rules apply to boxed sums. A constructor carries
its nominal sum type even when the compiler uses a tuple of concrete fields
to release it. For example, an update from `Label(s)` to `Amount(n)` must
release the old string before storing the integer. The caller can supply
either variant, so the helper follows tests of that box's tag and narrows
the possible old layouts on each branch. A write needs one known layout.
Variants with identical fields can share a proof. A tag read from a nested
value gives no evidence about the enclosing box.

A shared input takes the copy path. A replacement that keeps a child,
such as `Waiting(s)` becoming `Sent(s)`, acquires its reference before
the old payload is released. Enums, transparent wrappers, nullable roots
and spare-value representations supply no box to overwrite. The `sum-call`
fixtures cover these ownership rules and a loop with space for fewer boxes
than iterations.

The analysis first propagates demand for collection updates. For example,
when updating `s.distance` with `Dict.set`, releasing the last reference to
`s` may let the dictionary update in place. Keeping `s` for record reuse
would force the dictionary to copy its path. Parameters already needed
for collection updates therefore skip the record guard.

The borrowing entry remains available to callers that need the original
record or a field projected from it. When a loop has a separate owning
entry, records of the same type as its owned state use the ordinary call
path. That entry has no consuming contract for the verifier to check.
Other temporary records in the loop can still transfer. Disabling tail-call
optimization disables this specialization so each recursive frame keeps
its arguments until it returns. The guard, both arms and the continuation
count toward the consuming worker budget.
The `record-call` fixtures exercise the heap limit, saved records, borrowed
fields and recursive updates.

## Indexed list loops

A private list of booleans can use packed storage even if the caller binds
the allocation size first. A guard may call a helper on scalar arguments
while the loop carries the buffer. The guard cannot access the buffer or
a previous version through those arguments.

SSA can version an indexed list loop at entry, with a checked worker and a
worker for in-bounds indices. The range proof covers inward-moving endpoints
and reads or writes at either endpoint. Successful list updates preserve
length, including across SSA joins whose incoming lists all preserve it. For
example, a prefix swap can use the entry check for both reads and both writes.
Read-only scalar loops can use the same interval across multiple lists. The
entry checks the length of each list used for an unchecked read. For strided
loops over shallow integer vectors, the worker carries the slice bases and
borrowed leaf tables across recursive calls and indexes their flat storage.
Other representations use the ordinary in-bounds worker.

A read-only scan can also match `List.getAt` at entry. One initial bounds
check selects a worker that reads the payload directly and carries the list
length. Every recursive step must keep the same list and prove its next
index in bounds. An invalid starting index enters the original checked scan.

A forward tail cursor can walk a singleton or three-node skew digit
directly. It keeps one pending right child and the original list. Larger
digits and mixed vector suffixes resume ordinary indexing at the logical
position.

Pure complementary Int64 filters over one list can share a stable partition.
A comparison can appear directly or in a helper whose sole operation is the
comparison. A zero difference also proves equality under wrapping subtraction.
The sign of a difference is insufficient to order the values across overflow.
The large-list worker streams one input buffer into three output buffers.

Map and filter fusion into a left fold can expand one level of straight-line
scalar helpers within the callback size limit. Each operation must be total.
For example, division still rules out executing a fold callback on rejected
elements. Fused callbacks can cancel `(x + y) - y` under Int64 wraparound.

A sole fold of `Bytes.toList(bytes)` can read the original byte payload in
order and invoke the same callback on each byte.

## Index bounds proofs

After inlining, SSA reuses ordered comparisons from dominating branch edges.
Length calls and header loads can describe the same immutable buffer. A
positive list length proves that its midpoint is an in-bounds index, so a
matched `List.getAt` can read the element directly.

For a monotone scan with one induction index, SSA can check each input
length at entry and select an unchecked worker. The proof covers consecutive indices, nonnegative
constant offsets, and signed remainders with a positive constant divisor.
Offsets compare the loop limit with the available space before doing index
arithmetic. An affine index such as `k * stride + start` can also enter the
unchecked worker. After proving a positive stride and an in-bounds start,
the guard divides the available space by the stride. This bounds the last
iteration without evaluating an overflowing product. Failed entry guards
select the checked worker. Dead length calls are removed with the checks
they served. Bounds analysis also runs on loops whose indexing checks were
first exposed by unboxing an immediate `List.getAt` match.
A scan with a fixed positive remainder can cache its in-bounds scalar
prefix when its loop range spans at least four periods. The cached worker advances a
wrapping slot and releases its private buffer on return.


MIR combines the lower and upper comparisons into one unsigned comparison
when the extent is known nonnegative. Native String and Bytes lengths are
stored in their buffer headers and satisfy this condition. LICM moves
header length reads out of read-only loops when the buffer is invariant.
Calls to the typed list length accessor can also move out of a loop when
their list is invariant. Raw accesses to internal list leaves retain their
memory dependency because the same offset can hold a reference count.

## MIR optimization

`src/passes/mir/MIR_Optimize.ml` and `test/fixtures/optimization/mir.opt` own:

- sparse conditional constant propagation over exact integer, Boolean, Float,
  String, Char, DateTime, Unit, and function-symbol values; bounded native
  integer ranges; fixed aggregate fields and constructor tags; uniform direct-
  call results; and executable CFG edges, including phi constants and non-
  executable predecessor removal. The default MIR pipeline also resolves copy
  chains, folds constant expressions, and rewrites reachable blocks in SCCP's
  output sweep instead of scheduling separate folding, copy, and unreachable-
  block passes. SCCP carries Boolean branch outcomes and bounded integer
  comparison ranges on executable edges. It joins these facts at block entries
  to prove repeated predicates after CFG joins. Boolean facts also flow through
  copies, negation, and the determinate outcomes of conjunction and disjunction;
  a known operand can determine the other from a composite outcome. SCCP defers
  unresolved branches until the value worklist settles, and then admits both
  edges when a condition remains unknown;
- dominator-scoped scalar and effect-free-call common-subexpression reuse;
- partial-redundancy elimination for non-trapping scalar arithmetic and unary
  expressions, translating operands through join phis and placing missing
  computations on the incoming paths that need them. Conditional edges are
  split when reuse covers more incoming paths than the new jumps. Path-specific
  results are merged with SSA phis.
- barrier-aware exact scalar heap-load reuse through `FloatSqrt`, `FloatAbs`, `FloatNeg`,
  `Int64ToFloat`, `FloatToInt64`, and `FloatToBits` locally, without exporting
  availability into dominated blocks;
- scalar store-to-load forwarding and overwritten-store elimination for
  word-aligned slots of fresh, unescaped heap allocations within a block.
- bounded recursive-loop unrolling, tail recursion modulo wrapping native
  integer operations or immutable constructors, effect-free call hoisting,
  affine induction reduction, and narrow counted-loop unrolling. An integer
  loop guard can also prove repeated strict upper-bound checks, and a
  guarded increment-by-one recurrence can prove nonnegativity. Threading a
  known-bit backedge combines consecutive wrapping counter increments.
  `MIRIntegerFacts` normalizes operand order and branch polarity, so
  `i < n` on the body edge and `n <= i` on the exit edge agree. An affine
  shift such as `(i << 2) + 1` advances by four. A zero mask edge can
  justify an exact signed power-of-two division in either loop threading
  or instruction selection.
- threading incoming edges through a Boolean phi branch when that edge
  determines the result. Dead branch elimination also bypasses empty
  regions with a common destination and merges equivalent scalar returns.
- linear basic-block merging with typed phi repair.

Memory, allocation, ownership, unknown-call, managed-result, and aliasing
barriers remain conservative unless a focused proof says otherwise. SCCP tracks
fixed fields only for aggregate-phi CFGs, never rewrites managed allocations or
calls away, and validates every exact fact against its MIR type. Float equality
and merging preserve IEEE NaN and signed-zero behavior by separating bitwise
constant identity from language comparisons.

Before ANF, semantic HIR leaf operations carry typed effect and alias
contracts. These contracts currently drive list-region verification and
liveness: constructors are fresh, map/reverse may reuse their source, and fold
has no managed result. They establish the proof boundary for future HIR
reordering and reuse passes; no optimizer treats opaque AST operands as pure.

## LIR, allocation, and backend optimization

ARM64 string concatenation copies eight bytes at a time and finishes
with byte loads and stores. The destination can be unaligned after a
short prefix, and neither loop reads beyond the source.

ARM64 also pairs adjacent field loads when both read the same base and
the first destination leaves that base intact. For example, a tuple's
two fields can share a load, but reading a nested tuple pointer and then
its second field still requires two dependent loads.

MIR lowering uses the allocator's known initial count for constant, aligned
raw blocks of 16 through 8192 bytes. For example, allocating 24 bytes writes
one at offset 16. A second store of one there is redundant if only aligned
words at offsets 0 and 8 have been initialized in the meantime. An intervening
byte write, alias, or call ends the proof.

On ARM64 the list tag selects the count offset and the final release path
together. Dictionary leaves use offset 16. Internal dictionary nodes derive
the offset from the bitmap and only visit children when the count reaches
zero. Shared nodes need no size calculation for recycling.

The ARM64 release helper uses the element, key and value release plans to
choose registers. For example, dropping a `List<Int64>` needs only the root,
the pending child count and scratch registers. A `List<String>` also needs
to release its strings, so the helper saves the additional registers once
for the entire traversal. Each pending child shares a stack entry with the
previous depth, which a single paired load restores with the child.

`src/passes/lir/LIR_Peephole.ml`, `src/passes/lir/RegisterAllocation.ml`, and the native
backends own:

- floating constant-load motion;
- dead multiply/subtract and floating arithmetic-copy fusion;
- ARM64 bit-clear fusion;
- ARM64 lowering of explicit fused operations in the trigonometric kernels;
- floating-point phi coalescing;
- authoritative entry-parameter placement; and
- CFG block placement that exposes native fallthroughs.

`LIR.layoutBlocks` follows false and jump successor chains, but places a single
non-entry return shared by multiple predecessor blocks last. This lets the
return fall through into the native epilogue without duplicating its cleanup or
instructions. Entry-return, multiple-return, and non-returning CFGs retain the
ordinary successor-chain policy.

The LIR fixtures, allocation tests, and target-specific generated-code tests
own register-liveness, interference, flags, and instruction-encoding safety.

## Rejected trials

| Trial | Why it is not retained | Revisit condition |
|---|---|---|
| Dead direct-parameter elimination | Added whole-program signature machinery but produced no measured workload improvement | A representative workload contains hot provably dead direct parameters |
| General captured-closure scalarization | A local one-scalar-capture prototype did not improve a real workload | A known higher-order chain, such as List filtering, demonstrates benefit while preserving capture ownership |

Do not treat a rejected trial as a permanent prohibition. Require a new
workload or correctness argument before rebuilding the discarded machinery.
