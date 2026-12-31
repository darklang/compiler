# Record parity evidence

Semantic comparison baseline: `darklang/dark@04fbe9dcc995c6188757d583e273cbd30a3e2d3d`.
The [source ledger](../../porting/README.md) owns current support and test dispositions.

| Contract | Compiler evidence | Pinned interpreter evidence | Result |
| --- | --- | --- | --- |
| Grammar | canonical `src/frontend/interpreter/Parser.ml` entry path | `LibParser/Parser.fs:1634-1644,1945-1970,2063-2077,2245-2399,2760-2805` | Named/qualified/generic construction, mixed separators, non-empty declarations/updates; anonymous literals rejected |
| Expression identity | `src/AST.ml` | `LibExecution/ProgramTypes.fs:479-493` | Explicit source name, resolved name, and ordered arguments |
| Declaration metadata | `src/frontend/WrittenChecking.ml` | `ProgramTypes.fs:594-610`; `RuntimeTypes.fs:1503-1513` | Declared/phantom parameters and order retained; first-declared lookup |
| Construction | type-checker record literal and `src/passes/anf/AST_to_SSA.ml` | `LibTypeChecker/TypeChecker.fs:1093-1246`; `ProgramTypesToRuntimeTypes.fs:1077-1102` | Duplicate/missing/unknown/empty/type validation and source-order evaluation |
| Access/update | type-checker access/update and ANF projection/clone | `Interpreter.fs:1985-2002,2260-2288`; pinned fixtures | Same behavior, with earlier AOT diagnostics |
| Patterns | parser, type checker, and lowering | pinned program/runtime pattern unions; CLI record docs | Bind the record then access fields |
| Runtime identity | record allocation/access operations | `RuntimeTypes.fs:790-804,984-990`; `Interpreter.fs:2236-2288` | Distinct descriptor slot and record-specific ANF operations |
| Ownership | `src/ir/anf/ANF.ml`, `src/passes/anf/ownership/RcSSARefCountInsertion.ml`, both backends | runtime `DRecord` owns its field values | Descriptor is immediate; concrete fields retain/release recursively |
| Equality | `src/frontend/WrittenChecking.ml`, generated equality helpers | `NoModule.fs:80-94` | Same-shape record declarations compare by named fields; aliases resolve together; nested records compare recursively |
| Rendering | `src/frontend/ValueRendering.ml` | `prettyPrinter/runtimeTypes.dark:500-525` | Resolved name/args, ordinal keys, recursive values, 80-character layout |

Generic aliases preserve their declared arguments while resolving the nominal
record or sum owner. Field access and constructors therefore work through
record, tuple, list, and sum aliases, including nested aliases imported from
sibling modules. The pinned interpreter tests in
`upstream/packages/darklang/tests/language/{aliases,records}.dark` cover
alias resolution, field access and updates.

Reading a field evaluates the receiver first. If the receiver always raises,
field access reports that exception. Record initializers evaluate fields in
source order, so the first raising field supplies the error.

A later use can constrain a field receiver in a let initializer. In
`Review.bottomUp`, concatenating the initially empty accumulator with
`List<Item>` gives the earlier `i.name` projection its record type. When
there is no such constraint and multiple records declare the same field,
the compiler rejects the ambiguous access. The regression is
`fold-record-field-inference.e2e`.

The local `test/fixtures/e2e/upstream/language/custom-data/` fixtures retain
compiler-specific cases, including missing fields in `record-field-acess.dark`
and duplicate fields in `records.dark`. The regressions in `records.e2e` and
`syntax/records.syntax` make AOT diagnostic phases explicit.

## Surviving compiler-only behavior

- Statically invalid operations fail during parsing or type checking.
- Generic records are monomorphized ahead of time; there is no runtime type
  inference.
- Native code stores a deterministic descriptor identity word instead of the
  interpreter's F# runtime object. Construction and field access retain nominal
  identity; equality can compare compatible records across declarations.

A record pattern names at least one field. Use `_` to ignore the record.
Constructor patterns with fields use parentheses, as in `Some(value)`.
