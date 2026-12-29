# Static trait contract

Semantic reference: `darklang/dark@a9d93efc853486244630dad693fe79f6f4882cf6`,
`backend/src/LibParser/{Parser,WrittenTypes}.fs`,
`backend/src/LibExecution/Traits.fs` and `packages/darklang/stdlib/traits.dark`.
The [source ledger](../../porting/README.md) owns current imported dispositions.

| Behavior | Static implementation | Regression coverage |
| --- | --- | --- |
| Trait and impl grammar, method aliases, multiple methods | Range-bearing syntax and source-unit flattening | `test/fixtures/syntax/traits.syntax` |
| Single, multiple, parameterized and type-declaration bounds | Parsed, retained and enforced on function calls and type uses | `test/fixtures/syntax/traits.syntax` |
| Concrete named method calls | Select an implementation and emit ordinary checked function calls | `test/fixtures/e2e/traits.e2e` |
| Method aliases | Validate against the referenced ordinary function signature | `test/fixtures/e2e/traits-alias.e2e` |
| Implementation methods as ordinary functions | Public `<Type>.<Trait>.<method>` spellings resolve to the existing method FunctionId when unique | `traits-upstream-shapes.e2e` |
| Trait method function values | Existing generic function references select static method targets before specialization planning | `traits-upstream-shapes.e2e`, `traits-method-values.e2e` |
| Identically shaped trait declarations | Coalesce identities using upstream hash-relevant fields; declaration/parameter names are cosmetic, binder names and method order are significant | `traits-content-identity.e2e` |
| Trait-aware sorting | Select `Compare.lessThan` statically for concrete list elements; retain structural fallback and stable equal ordering | `traits-sort.e2e` |
| Unknown trait, missing impl, incomplete method set, wrong signature | Frontend compile errors | `traits-{unknown,missing-impl,method-set,wrong-method}.e2e` |
| Competing identical implementations | Compile-time ambiguity when selecting a call | `traits-ambiguous.e2e` |
| Traits as value types | Traits are excluded from the nominal type catalog | `test/fixtures/e2e/traits-as-types.e2e` |
| Bounded generic specialization | Typed calls resolve after substitution, before ordinary dependency planning | `traits-generic.e2e`, `traits-multiple-bounds.e2e`, `traits-generic-values.e2e`, `traits-bound-failure.e2e` |
| Bounds on generic types | Check construction, signatures and declaration field types | `traits-type-bounds.e2e` |
| Generic/conditional implementations | Directional argument matching, recursive obligations, blanket fallback and static specialization | `traits-conditional.e2e`, `traits-concrete-arguments.e2e`, `traits-generic-alias.e2e`, `traits-patterns.e2e`, `traits-shared-alias.e2e` |
| Receivers and operators | Static receiver calls, record-field precedence, custom and bounded-generic operators; primitive fast paths preserved | `traits-receivers.e2e`, `traits-receiver-parameters.e2e`, `traits-receiver-ambiguity.e2e`, `traits-operators.e2e` |
| Upstream stdlib traits and hosted packages | Pinned trait declarations and implementations, native primitive adapters, hosted imports by package location | `traits-stdlib.e2e`, `traits-stdlib-identities.e2e`, `hosted/traits.e2e`; package discovery limitations below |

## Static selection and identity

Trait obligations remain in the immutable checked catalog. After type
substitution, specialization resolves calls to canonical ordinary method
FunctionIds before dependency planning; final preparation rejects unresolved
obligations. Method partial values infer their self type and become ordinary
captured lambdas. There is no trait-specific runtime or backend ABI.

Conditional implementations use directional argument matching and recursive
obligations. Known unsatisfied bounds must be discharged before receiver-owner
ambiguity checks. Different implementations keep independent identities even
when they alias the same function. Equally applicable competitors are compile
errors, without newest-wins arbitration.

Implementation parameters can be explicit or inferred from variables in the
self type and trait arguments, matching the interpreter. Explicit parameters
retain their order and bounds; inferred parameters follow in first-seen order.
Methods share these parameters, which remain generic during signature checking.
For example, `impl Zero for List<'a>` binds `'a` implicitly, while
`impl<'a: Show> Show for List<'a>` also requires `Show` for its elements.
`traits-implicit-parameters.e2e` covers both forms and rejects concrete
specialization of a generic implementation method.

Trait coalescing uses binder names, method order, method signatures, and
bounds. Declaration and parameter names are cosmetic. Hosted imports reject
historical trait method permission ceilings because the corresponding
signatures have distinct identities. Traits have a separate namespace from
nominal types.

Primitive methods reuse existing arithmetic, comparison, bitwise and rendering
functions. Fixed-width powers use wrapping repeated squaring without allocating
an unbounded intermediate. Sorting resolves Compare statically before ANF and
retains stable equal ordering and structural fallback. Caller-local implementations
must not reuse an incompatible cached structural/blanket result.

The pinned blanket grammar uses `for ('a)`; it does not introduce a lexer
extension for a bare apostrophe immediately after `for`. Local pipeline
lookahead and checking share `WrittenPipeSupport.lower`, giving piped lambdas
the same contextual parameter types as ordinary calls. Unsatisfied inferred
bounds and mixed arguments still fail during checking.

## Hosted package boundary

Imports fetch trait/impl kinds by name/hash, retain canonical hashes and
locations, render bounds and follow method dependencies. The `/:location`
module browser discovers active implementations and child modules without an
explicit method reference. If a nominal leaf shadows a module, discovery uses
`/search?modules=...&searchDepth=direct&entityTypes=module` before browser leaves.
Alias-only impls have no method child module; discovery probes
`<module>[.<Type>].<Trait>` for known traits. Legacy services retain name/hash
lookup. Required missing dependencies are errors.

Hosted lookups reuse declarations at package locations the compiler already
provides. For example, discovery of `Darklang.Stdlib.Int64.Negate` reuses the
implementation from the pinned stdlib. An implementation at
`Other.Package.Int64.Negate` still participates in checking and selection.
A wrong method signature is a compile error. If both implementations are valid
and equally applicable, an Int64 call to `Negate.negate` is ambiguous.
Caller type metadata composes into helper specialization without importing
caller implementation catalogs. Hosted regressions cover local HTTP
discovery, pipelines, stdlib bounds, method aliases, ambiguity/missing impls,
identity metadata and offline inventory reuse. These are controlled-service
checks, not a claim about a deployed remote service.

## Scope and regression boundaries

Selection finishes at compilation. For a concrete recorded choice in a hosted
body, the compiler fetches the saved method function by hash, checks its
signature, and resolves a direct call to that revision. Different revisions
of the same method can appear in one binary. Ordinary calls use the available
implementation catalog. Saved `EFnName.boundImpls` and `EPipeFnCall.boundImpls`
supply a method per type parameter and trait to the bounded generic. A generic
callee can forward those choices to its own callees. The compiler validates
the supplied methods against the instantiated bound signatures and gives each
distinct choice set its own generic function identity. For example, two
recorded calls to `describe<Int64>` can use different saved `Display` methods
in one executable.

The pinned interpreter tests live in `upstream/packages/darklang/tests/language/traits.dark`
and `upstream/packages/darklang/tests/stdlib/`. The local
`test/fixtures/e2e/upstream/language/traits.dark` uses the separate module
`Darklang.Language.Tests.CompilerTraits` for additional cases,
including BigInt implementations and AOT diagnostic expectations. The
original trait reference is in `test/fixtures/upstream-reference/language/traits.dark`.
Fixture-only equality adapters omit interpreter counters and reflective
mismatch rendering. Selected rendering tests cover primitive rendering regressions.

`float-callee-constants.e2e` covers NaN and signed-zero summary identity: summaries
must compare exact Float bits, not ordinary NaN equality. Keep this boundary
when changing generic utility specialization.
