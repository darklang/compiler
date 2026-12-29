# Lists

Dark lists are immutable sequences represented as direct-payload skew-binary
random-access lists over an optional flat vector. The representation is persistent and uses reference
counting for every shared root, structural edge, and managed element payload.

## Surface Syntax

```dark
[]                       // empty list
[1, 2, 3]                // comma-separated literal
[1, 2, 3,]               // a trailing comma is accepted
[left] @ [middle, right]  // right-associative append
Stdlib.List.prepend(xs, x) // prepend a value
```

Newlines may also separate literal elements. A line aligned with or outdented
from the formatter's two-column list indent starts a new element when the
previous line ends in a value; a deeper-indented line continues the current
application. All separator forms normalize to one homogeneous `ListLiteral`;
semicolons are rejected, and spread syntax is not part of the language.

Pattern matching supports empty, exact-length, and head/tail forms:

```dark
match xs with
| [] -> "empty"
| h :: t -> "non-empty"
| first :: second :: rest -> "at least two"
| [a, b] -> "exactly two"
```

`::` is a right-associative pattern operator. It is not an expression-level
constructor; use `List.prepend` to prepend, `List.append` to append one value, and `@` or `List.concat` to concatenate lists.

## Runtime Representation

The empty list is `0`. A non-empty root is a short spine of digit nodes. Each
digit points to one complete skew-binary tree and the remaining digits.

| Tag | Node | Fields before refcount | Allocation |
|---|---|---|---|
| 1 | digit | weight, suffix length, tree, rest | 40 bytes |
| 2 | leaf | element | 16 bytes |
| 3 | internal tree | element, left, right | 32 bytes |

The low three pointer bits hold the tag. Every node has a trailing refcount.
Elements are stored directly in both leaves and internal tree nodes, avoiding a
separate wrapper allocation per internal value. The cached suffix length makes
`length` constant time.

The skew invariant permits at most two leading trees of the same weight. A
prepend combines two equal leading trees with the new value as their parent;
otherwise it adds a weight-one tree. Removing the head either drops a
weight-one digit or splits one complete tree into two child digits.

A list built whole is a vector instead: a 32-way radix tree of flat nodes, so
reading it costs one load per level and about 8.5 bytes per `Int64` element.

| Tag | Node | Fields before refcount | Allocation |
|---|---|---|---|
| 4 | vector root | start, length, tree, shift | 40 bytes |
| 5 | vector inner node | count, 32 children | 272 bytes |
| 6 | vector leaf | count, 32 elements | 272 bytes |

Element `i` is slot `start + i` of the tree; `length` sits where a digit keeps
its suffix length, so `length` reads both shapes alike. `map`, `reverse`,
`sort`, `concat` (when its left side is the longer) and the builders on top
of them (`range`, `filter`, ...) make a
vector when the result has more than 32 elements. `push` onto a vector adds a
skew digit whose rest is the vector, so a list is a skew prefix of pushed
values over at most one vector. `tail` and `drop` of a vector share its tree
and move `start`; `setAt` copies the path to the element.

## List patterns

After the nonempty check, a pattern such as `head :: tail` can read the head
directly from the first digit's tree. A vector uses the indexed read at zero,
which accounts for the slice's start offset. For example, after dropping 32
elements of a 65-element vector, the head is in slot 32 of the underlying tree.

The compiler can omit the vector check when all callers supply lists made
entirely of skew digits. This property holds for list literals and survives
taking a tail, including in recursive calls. A single pushed digit gives no
such guarantee about the rest of the list.

A head read through the erased word accessor borrows the element from the
matched list. Reading a record field can therefore keep the list alive without
retaining the record separately. Returning the record or capturing it in a
closure still requires an ownership edge.

When a matched skew digit has weight one, its tail already exists in the
next digit. Pattern lowering can load and retain that suffix directly once it
knows the list is nonempty and skew. Larger digits still split their tree.

A tail-recursive walk with scalar state can own each successive tail. The
vector pattern advances the slice window in place when the loop's current
root has one owner and the next iteration takes over that ownership. If the
root is shared, the tail gets a new root over the shared tree. A sum over a
sliced vector can therefore reuse its current root after the first step,
even if the caller still holds the original slice.

## Complexity

| Operation | Complexity |
|---|---|
| `push`, `head`, `tail`, `length`, `isEmpty` | O(1) worst case (`head` of a vector: O(log₃₂ n)) |
| `getAt`, `last`, extension `getAtOrDefault`, private `setAt` | O(log n); on a vector O(log₃₂ n) |
| `map`, `filter`, `reverse`, `append` | O(n) |
| `pushBack`, `dropLast` | O(n) |

`map` of up to 32 elements preserves the forest shape and allocates one output
tree node per element plus one digit per source digit; longer results are
vectors. Traversal-oriented operations use repeated
head/tail with O(1) prepend accumulators and reverse once where order requires
it. Workloads that repeatedly append at the right should instead build in
reverse with `push`.

## Public Contract

`Stdlib.List.empty` is a polymorphic value, not a nullary function. Public
indices, counts, lengths, range bounds, chunk sizes, and comparator results use
arbitrary-precision `BigInt`; native operations perform checked conversions.
`range` includes both bounds, `repeat` validates negative counts and returns a
`Result`, and exact `zip` returns an `Option` while `zipShortest` truncates.

The module also provides the interpreter-compatible traversal, predicate,
pairwise, sorting, uniqueness, grouping, partition, iteration, random-element,
and chunking functions. See [list compatibility](../../compatibility/stdlib/lists.md) for the
revision-stamped signature and behavior matrix. Names beginning with `__` are
private compiler implementation surface.

## Lowering and Reference Counting

List literals are built directly in
`src/passes/anf/AST_to_SSA.ml`; they do not call a sequence of public
list functions. Metadata uses `RawWriteWord`, while element and child edges use
typed `RawSlotInit<T>` so the backends retain managed ownership.

ARM64 and x64 use specialized iterative list-release helpers. When a node's
refcount reaches zero, the helper releases its direct element payload according
to `RcReleasePlan`, schedules its structural children, and returns the raw block
to the allocator's size-class free list. This covers dynamic strings and bytes,
nested lists and dicts, closures, tuples, records, and boxed sums without a
garbage collector.

## Implementation Files

| File | Purpose |
|---|---|
| `packages/darklang/stdlib/list/__skewList.dark` | representation and primitive operations |
| `packages/darklang/stdlib/list.dark` | public list functions |
| `src/passes/anf/AST_to_SSA.ml` | literal and pattern lowering |
| `src/passes/anf/ownership/RcSSARefCountInsertion.ml` | list lifetime insertion |
| `src/backend/arm64/Backend_Arm64_CodeGen.ml` | ARM64 ownership helpers |
| `src/backend/x64/CodeGen_X86_64.ml` | x64 ownership helpers |

for the current memory-management task breakdown.
