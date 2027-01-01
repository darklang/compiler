# Self-Recursion Loop Lowering

Direct self-recursive tail calls lower to control-flow loops instead of native
calls. This removes call overhead and keeps stack usage constant.

```dark
let sumTo(n: Int64, acc: Int64): Int64 =
  if n <= 0s64 then acc else sumTo(n - 1s64, acc + n)
```

## Lowering

Lowering high-level SSA to SSA-form MIR turns an eligible direct self-tail call
into a jump to the loop header. The header has phi inputs from function entry
and the recursive backedge, carrying the initial and next parameter values.
No separate MIR SSA-construction pass is required.

Register allocation resolves those phis into predecessor copies. Code
generation then emits the copies and a local branch rather than a call.

## Parallel parameter updates

Recursive arguments can depend on parameters whose locations they replace. A
swap such as `loop(b, a)` therefore has parallel-move semantics. Argument
values are captured before destinations are overwritten, and cyclic register
moves use a temporary location. The same rule applies to integer and floating
point parameters.

## Aggregate parameters

Before reference counting, SSA can split one tuple or record accumulator
into separate worker parameters. For example, a recursive call that updates
`{ state with items = updated, count = state.count + 1s64 }` can pass
`updated` and the incremented count directly. The list then participates in
the usual ownership analysis. A saved version still protects its contents.

Every self-tail call must forward the accumulator or supply all fields of
a known constructor. Record updates already contain projections of the
unchanged fields. The pass checks the instantiated record layout, follows
aliases and rejects uses that need the current aggregate intact, such as a
snapshot passed in a second argument. Fields can be immediate values,
strings or lists with non-observable destruction. The expanded signature
must fit both register banks to avoid packing arguments on each iteration
or exceeding the floating-point argument limit.

The original entry projects the fields once and keeps its signature.
A direct caller that constructs the argument in the same block can supply
the fields itself. Ordinary escape analysis then removes constructors
whose remaining uses need only their fields. If the function returns the
accumulator directly, each such exit constructs the result from the final
fields. For example, a counter that returns its record after 100,000
updates can allocate the result once, preserving the caller's initial
record. Reference counting handles the returned child references, even
when the loop runs zero times.

## Ownership

Reference-count insertion must prove that cleanup can occur before the
backedge. Managed accumulator replacement transfers ownership into the next
iteration and releases the previous value exactly once. When that proof is not
available, the call stays on the general tail-call path.

Only direct self-recursion uses this loop lowering. Mutual recursion uses the
ordinary tail-call mechanism described in [tail calls](tail-calls.md).

Non-tail native-integer recursion can become a loop when the recursive result
is combined only by modular addition, recursive-left subtraction, or
multiplication. This applies to every signed and unsigned 8-, 16-, 32-, and
64-bit width, including the corresponding pure `Stdlib` operator wrappers.

Linear recursion beneath immutable constructors uses destination passing.
Fixed-block sum constructors and records allocate their outer block before the
backedge and fill the recursive slot through a compiler-private raw view. List
prepending uses a reverse accumulator and the existing `__reverseInto` kernel,
so it remains linear-time without depending on the skew-list representation.
The transformation requires every self call to have an eligible constructor
boundary and does not move effectful field evaluation across recursion.

Focused behavior is covered by `test/fixtures/e2e/tailcall.e2e`,
`test/fixtures/e2e/tco-refcounting.e2e`,
`test/fixtures/e2e/tail-recursion-modulo-constructor.e2e`, and the optimization
fixtures under `test/fixtures/optimization/`.
