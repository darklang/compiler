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
- Compiler preparation and ANF lowering accept only `CheckedAST.program`.

### ANF (A-Normal Form)

Closed scalar-list regions pass through typed collection/storage/ownership
stages before ordinary ANF lowering. See
[compiler-selected list arrays](runtime/list-array-reuse.md) for the supported
boundary, storage contract, and remaining general HIR migration.

- All intermediate values have names (no nested expressions)
- Evaluation order is explicit
- Enables:
  - **Monomorphization**: Generate specialized code for each generic instantiation
  - **Lambda lifting**: Convert closures to top-level functions
- Types defined in `src/ir/anf/ANF.ml`

### High-level SSA

`src/ir/anf/SSAANF.ml` converts structured ANF into typed blocks with ordered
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
  - `src/backend/arm64/Backend_Arm64_Binary_Generation_ELF.ml`   — ARM64 Linux
  - `src/backend/x64/Binary_Generation_ELF_X86_64.ml`     — x86_64 Linux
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
- `CompilationSession`: scoped dependency and backend caches.
- `CompilerExecution`: running generated binaries with target and timing.
- `CompilerReachability`: stdlib function inventory and reachability queries.

The driver `execute` is distinct from the Dark `Stdlib.Cli.execute` effect.
CLI/process operations remain typed through ANF, MIR, and LIR and reach the
native syscall/ABI boundary only in the selected backend. See
[CLI/process/host/input parity](../compatibility/cli-process-host-input.md).

## Compiler Cache

A caller can give related programs a `CompilationSession`. The session reuses
checked declarations converted to ANF, complete lowered dependencies, and
backend artifacts. Disposing it drops the local entries. One-shot compilation
works without a session. Use `./run-tests --ai --no-e2e-cache` to exercise that
path for E2E programs. Both modes use the same prepared library and preambles.

Each E2E file owns its session. Files using the same loaded library can also
share ARM64 instructions and prepared emission chunks for that library’s exact
immutable function bodies. The ordinary and imported libraries have separate
owners. An ordinal locates a candidate in the library’s function summaries.
The body must be the same object, all required layout decisions must already
be available, and the target and code generation options must match. A local
specialization or a function rewritten with different helper IDs stays local.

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
