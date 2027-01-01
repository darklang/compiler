# Dict: public contract and private HAMT

This document distinguishes Dark's public dictionary contract from the native
HAMT that implements it.

## Public type and literals

`Dict<Key, Value>` specifies a key type and a value type. For example, a
dictionary indexed by `Int64` can pass its keys directly to `Stdlib.Dict.get`
and `Stdlib.Dict.set`.

```dark
let names: Dict<Int64, String> = Dict { 42s64: "answer", 7s64: "days" } in
Stdlib.Dict.get(names, 42s64)
```

This returns `Some("answer")`. Use `Dict { }` for an empty literal and
`Dict { "Content-Length": "0", "": "empty key" }` for String keys. Entries use
the same key and value types throughout a dictionary. Literals evaluate entries
in source order and keep the last value for an equal key.

The public API also accepts admissible structural keys, such as tuples and lists.
JSON object conversion uses String keys.

## Public `Stdlib.Dict` surface

`Stdlib.Dict.empty` is a polymorphic module value. Constructors such as
`singleton` and `fromList` infer the key and value types from their arguments.
Lookup and update operations take keys of the dictionary's key type. `keys`
returns a list of that type. The callbacks to `map`, `iter`, `filter`, and
`filterMap` receive the key before the value.

## Observable behavior

- `set`, `setOverridingDuplicates`, `fromList`, and
  `fromListOverwritingDuplicates` keep the last value for an equal key.
- `merge` keeps the right-hand value where both dictionaries contain a key.
  Removing an absent key has no effect.
- `get` returns `Some(value)` for a present key and `None` for an absent key.
- Public traversal and rendering use canonical key order. String keys are ordered
  by Unicode code point.
- Equality compares entry counts and key membership, then compares the
  corresponding values using their ordinary equality semantics.

## Private generic HAMT

The public operations and compiler-owned consumers share the generic
persistent hash array mapped trie (HAMT) in
[`__hamt.dark`](../../../packages/darklang/stdlib/dict/__hamt.dark).
The compiler represents a dictionary as `TDict(keyType, valueType)` and
specializes native helpers for both types.

The private representation has four root tags:

- `0`: empty/null root
- `1`: bitmap-compressed internal node
- `2`: leaf containing key, value, and refcount
- `3`: full-hash collision node containing inline key/value pairs and refcount

Hashes are consumed six bits at a time, giving 64-way branching. Updates
share unaffected children and copy nodes on the modified path when needed.
Uniquely owned nodes can be updated in place. An internal node can have a
shared child even when its own count is one, so each level checks its own
count. For example, after copying a root to update one key, another branch
may still belong to an older version.

Setting a key always leaves a nonempty subtree. During an in-place update,
a recursive call can therefore return the empty root to indicate that the
parent already owns the result. In this case the parent keeps its slot and
avoids a retain and release. A nonempty replacement transfers into the slot
and the parent releases the displaced child. The outer call always returns
the actual updated dictionary.

### Native layouts

```text
internal:  [bitmap, child0, ..., childN, refcount]
leaf:      [key, value, refcount]
collision: [count, key0, value0, ..., refcount]
```

Tagged Dict roots use `__dict_to_rawptr` for a borrowed untagged view and
`__rawptr_to_dict` to create a managed tagged root. Typed `__raw_slot_init`
edges retain managed keys, values, and child Dict roots. Releasing a root walks
the concrete type-directed release plan, including collision payloads.

## Implementation and coverage

The contract is anchored in:

- `src/DarkStdlib.ml` for native intrinsic registration
- `src/backend/arm64/runtime/` and `src/backend/x64/runtime/` for native
  allocation, output, and failure behavior
- `src/frontend/WrittenChecking.ml` for public typing and equality
- `packages/darklang/stdlib/dict.dark` for the public module
- `packages/darklang/stdlib/dict/__hamt.dark` for private generic storage
- `test/fixtures/e2e/stdlib-internal/builtins/dict_parity.e2e` and pinned upstream Dict/edict cases for the
  language boundary
- `test/fixtures/e2e/stdlib-internal/dict-hamt.e2e`, refcounting tests, and
  architecture tests for private generic-key, collision, sharing, and ownership
  behavior

The interpreter implements dictionaries with F# `Map`. The interpreter and
native HAMT share the language-visible dictionary semantics.
