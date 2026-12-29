# Remaining SSA boundary work

Checked lowering emits high-level SSA for program expressions, user
functions, preambles, packages, and the standard library. Early dependency
planning, external inlining templates, accumulator helper generation, and
reference-count insertion operate on typed SSA blocks. Tail-call detection also
rewrites SSA blocks directly. The native launch
wrapper also builds SSA directly. The [pipeline](../compiler/pipeline.md)
owns the implemented architecture.

## Remaining ownership verification

Complete the ownership contract for managed joins and loops. Reference-count
insertion uses edge liveness to transfer managed values and retain borrowed
projections. Represent each edge argument as an owned transfer or a verified
borrow. Verify each predecessor independently and ensure a borrow's owner
survives through the successor's last use. Preserve path-local releases,
returned accumulators, record reuse, closure captures, raw slots, and
consuming terminal output.

## Invariants and acceptance

SSA definitions dominate uses; edge arguments match ordered typed block
parameters. Every value has one definition and every block has one terminator.
SSA identity, effects, alias facts and ownership contracts remain distinct.
Maintain independent SSA and ownership verifiers after construction and
transformations. Preserve exact evaluation order, self-recursive parameter
swaps, Float loop values and AOT match diagnostics.

Recover a type at each definition before freshening identities. Use-site facts
for tuple/raw projections and closure returns must survive; unresolved types
must resolve before MIR lowering. Do not introduce an SSA-to-ANF round trip or
a second production pipeline to avoid completing an ownership migration.

Keep HIR analyses that supply independent semantic or list-region proofs. Move
whole-function ownership work to the production graph where that removes
duplicate analysis; discard a general HIR representation if it becomes only a
second copy of the same function. Re-establish proofs after cloning or
monomorphization changes functions.

Each slice must cover user, expression, stdlib, preamble and package entry
points, remove its superseded path, and satisfy the
[verification policy](../contributing/verification.md). Measure graph/analysis
cost and generated-code performance against the task parent.
