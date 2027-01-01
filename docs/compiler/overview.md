# Architecture

Recursive declaration identity, grouping, and interpreter parity are specified
in the [recursion compatibility ledger](../compatibility/language/recursion.md).

Name resolution is a semantic boundary between parsing and ordinary type
checking. See [Name resolution parity](../compatibility/language/name-resolution.md) for the identity
model, context precedence, diagnostics, and pinned interpreter evidence.

## Design Philosophy

- The compiler is designed to eventually be rewritten in Darklang itself
- Generate Mach-O/ELF binaries directly without using an assembler or linker
- Functional OCaml algorithms with explicit interfaces and local I/O/cache mutation

## IR Pipeline

```
Source -> WrittenTypes -> Checked AST -> ANF -> high-level SSA -> MIR -> LIR -> RegAlloc -> CodeGen -> Encode -> Binary
```

Passes 1-5 run through parsing, type checking, target-independent IR lowering,
and register allocation. Passes 6-8 (CodeGen, encoding, binary output) live
under `backend/arm64/` or `backend/x64/` depending on the target.

### Why Multiple IRs?

Each IR is designed to make specific transformations easier:

| IR  | Purpose                | Key Transformations                                       |
|-----|------------------------|-----------------------------------------------------------|
| AST | Close to source syntax | Type checking, error messages with source locations      |
| ANF | Explicit eval order | Structured lowering and accumulator helpers |
| High-level SSA | Typed blocks and edges | Optimization, inlining, specialization, escape analysis, ref counting |
| MIR | Lower control-flow graph | SSA-form lowering and target-independent optimization |
| LIR | Close to machine code  | Register constraints, instruction selection               |
| ISA | Architecture-specific  | Encoding, branch offset calculation (ARM64 or x86-64)     |

### Written and checked ASTs

- The copied interpreter parser produces `WrittenTypes`. Validation runs on
  that source representation before `src/frontend/WrittenChecking.ml` resolves names and
  types directly into `CheckedAST.program`.
- Successful checking constructs the distinct recursive nodes in
  `src/CheckedAST.ml`. Required lambda types, typed recursion evidence, canonical
  nominal references, and checked value definitions are structural there,
  rather than optional phase flags.
- Compiler preparation and SSA lowering accept only `CheckedAST.program`.

### High-level SSA

Closed scalar-list regions pass through typed collection/storage/ownership
stages as part of checked-to-SSA lowering. See
[compiler-selected list arrays](runtime/list-array-reuse.md) for the supported
boundary, storage contract, and remaining general HIR migration.

- All intermediate values have names (no nested expressions)
- Evaluation order is explicit
- Enables:
  - **Monomorphization**: Generate specialized code for each generic instantiation
  - **Lambda lifting**: Convert closures to top-level functions
- Instruction and operand types are defined in `src/ir/anf/ANF.ml`

`src/ir/anf/SSAANF.ml` lowers checked expressions into typed blocks with ordered
parameters and explicit edges. Optimization, inlining, higher-order/direct-call
specialization and escape analysis operate on those blocks. Reference-count
insertion follows, then ownership-safe tail-call detection. The
[pipeline reference](pipeline.md) owns the exact production pass order.

### MIR (Mid-level IR)

- Control Flow Graph (CFG) representation
- Basic blocks with explicit jumps
- Platform-independent
- SSA form for optimizations
- Types defined in `src/ir/mir/MIR.ml`

### LIR (Low-level IR)

- Close to machine instructions but still target-independent
- Virtual registers (unlimited)
- Calling convention handling (via `Platform.Arch`)
- Types defined in `src/ir/lir/LIR.ml`

## Memory Management

Uses reference counting (not tracing GC):

1. `src/passes/anf/ownership/RcSSARefCountInsertion.ml` inserts inc/dec operations in high-level SSA
2. Runtime functions handle actual ref counting
3. Borrowed calling convention: callers retain ownership

Why ref counting?
- Deterministic deallocation
- Simpler to implement correctly
- Works well with the functional style

## Type System

- **Monomorphization**: Generics are expanded at compile time
- No runtime type information for generics
- Type and layout metadata remain available where ownership and native lowering need them
- Supports: primitives, tuples, records, ADTs, lists, functions

## Platform Support

- ARM64 and x86_64 on macOS and Linux.
- Direct binary generation — no external assembler or linker:
  - `src/backend/arm64/Binary_Generation_MachO.ml` — macOS ARM64 and x86-64
  - `src/backend/binary/ELF.ml` — Linux ARM64 and x86-64
- The host OS/architecture pair is validated once as a `Platform.Target`
  before stdlib construction. Register allocation, backend selection, runtime
  generation, and binary emission receive that target explicitly.
- Adding a new architecture: add a case to `Platform.Arch`, create
  `backend/<arch>/` instruction selection, encoding, resolution, and binary output,
  and wire it into `BinaryOutput.generateBinary`.

## Compiler Library API

`CompilerLibrary.compile` accepts a `CompilationContexts.CompileRequest`. The
supporting APIs have explicit owners under `driver/`:

- `StdlibCompilation`: stdlib prebuilding and concrete specializations.
- `PreambleAnalysis` and `PreambleCompilation`: reusable source environments.
- `PreparedLibrary` produces and reads explicit standard library files.
- `CompilerExecution`: running generated binaries with target and timing.
- `CompilerReachability`: stdlib function inventory and reachability queries.

The driver `execute` is distinct from the Dark `Stdlib.Cli.execute` effect.
CLI/process operations remain typed through ANF, MIR, and LIR and reach the
native syscall/ABI boundary only in the selected backend. See
[CLI/process/host/input parity](../compatibility/cli-process-host-input.md).

## Compilation order

[Pinning](../porting/README.md) records upstream declaration dependencies.
The driver resolves them against the current compiler, checks the available
bodies and contracts once, then removes dependents of failed imports. For
example, a callback that fails checking also makes its caller unavailable.
The test runner
includes upstream test helpers and builds one library for unit tests, local
E2E tests and imported tests. The checked program goes directly to lowering.
Only imported tests can refer to upstream test helpers such as
`Darklang.Stdlib.Float64.Tests.nan()`.
Local tests share the same compiled functions and enum layouts. Their checker
excludes test declarations and trait implementations, so an imported
`Show` implementation cannot affect a local trait with the same signature.

The CLI checks its application scope separately with test sources excluded.
The runner checks and plans the preambles of one file at a time. It keeps
the concrete bodies discovered while following local generics. A request
such as `List.setAt` on integers can extend the shared library for later
files in the same visibility scope. When a preamble declares its own types,
its extension stays private. Two files can each define `Item` with different
fields. After each file the runner releases the checked preambles.

An entry expression uses the checked declarations and trait catalog in
scope. The checker still resolves the expression in its own module with
the caller's access rules. A unit that adds declarations or saved package
bindings runs declaration checking first.

Test expressions can introduce additional requests through their values,
JSON operations or diagnostic renderers. Planning follows those steps and
precedes lowering. For expressions without a preamble, the runner compiles
closed library requests such as `Dict.fromList<String, Int64>` as part of
the library. A successful compilation passes that library to later tests
in the same visibility scope. Open requests and expressions with private
types stay local. A shared function equality helper propagates its closure
layout requirement to callers through the call graph. Lambda lifting uses
these signatures only when the current unit references those callers.
The test library also supplies existing equality helpers,
structural renderers and the failure reporter for named package tests.

The library groups record and sum declarations by structural shape once,
before generating diagnostic renderers. Result and diagnostic renderers use
those groups while both declaration maps are unchanged. Adding a second type
with the same cases can change how the first type prints, so a changed map
requires regrouping. Each view applies its own aliases after grouping.

On ARM64 the runner prepares relocatable instructions for shared output
routines and their dependencies. For the unfiltered E2E suite with leak
checks and the free list enabled, it adds library functions with at least
three distinct callers other than themselves. The runner follows their
dependencies in the allocated library graph before compiling test files.
For example, the HPACK Huffman decoder's symbol lookup has one caller
and is included through that caller. Filtered runs and upstream
classification trials keep the smaller selection.

Preparation uses the registers written by each direct callee to finalize
caller saves. Each executable selects its reachable functions and checks
the allocated body, callee writes, target, options and symbol bindings
before using prepared code. Two versions with
the same ID can therefore appear in one executable.
Each executable still plans its runtime helpers, pools and final addresses.

The host suite builds its library in the test process and runs unit tests and
E2E tests in sequence. CI uses `--target=TARGET --prepare-test-library=FILE`
once for the two cross-target checks. Each check then uses
`--target=TARGET --test-library=FILE`.
Only use products made by the same trusted executable.

The `_start` trampoline calls `__dark_compiler_program_entry`. Each program
produces fresh functions for both. Two expressions such as `0.0` and `-0.0`
must retain distinct bits even when their generated functions have the same
name and compare equal using OCaml numeric equality.

## Key Invariants

Each pass must maintain certain properties:

| Pass        | Input Invariant     | Output Guarantee                         |
|-------------|---------------------|------------------------------------------|
| Parser      | Valid source string | Well-formed parsed AST                   |
| TypeChecker | Well-formed parsed AST | Structurally valid checked AST        |
| AST->ANF    | Checked AST         | All expressions named, lambdas lifted    |
| ANF->SSA | Named expressions | Typed blocks, unique definitions and explicit edges |
| SSA->MIR | Typed ownership-checked blocks | SSA-form MIR with typed phis |
| MIR->LIR    | Valid CFG           | Target-compatible LIR instructions       |
| RegAlloc    | Virtual registers   | Physical registers assigned              |
| CodeGen     | Physical registers  | Valid ISA instruction sequence           |
