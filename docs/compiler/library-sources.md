# Embedded library source inventory

[`library-sources.list`](../../library-sources.list) lists every compiler
replacement and supplemental source in build order.
[`porting/upstream-sources.list`](../../porting/upstream-sources.list) lists the
imported sources at the revision in [`porting/sources.yaml`](../../porting/sources.yaml).
The [porting ledger](../porting/README.md) tracks which upstream declarations the
compiler selects or replaces. The [import guide](../porting/upstream-import.md)
describes how selection works.

## Source mappings

The paths below are relative to `packages/darklang/`. See the
[standard-library layout](source-organization.md#standard-library-layout) for
naming and placement conventions.

| Compiler source | Module or origin |
|---|---|
| `stdlib/__types.dark` | Compiler representations of the root `Uuid`, `Float32`, and `Decimal` types |
| `stdlib/__noModule.dark`, `stdlib/__print.dark` | Functions declared directly in `Darklang.Stdlib` |
| `stdlib/__traits.dark` | Compiler helpers for inspection, interpolation, and raising. Trait declarations come from the interpreter's `stdlib/traits.dark`. See [trait compatibility](../compatibility/language/traits.md). |
| `stdlib/__bigInt.dark` | Compiler helpers for `Darklang.Stdlib.BigInt`. Public functions such as `mod` come from the interpreter's `stdlib/bigInt.dark`. |
| `stdlib/__builtin.dark`, `stdlib/__builtin/` | Compiler implementations of interpreter `Builtin` functions |
| `stdlib/list/__skewList.dark`, `stdlib/list/__listArray.dark` | Native representations in `Darklang.Stdlib.List` |
| `stdlib/list/sortByComparatorHelpers.dark` | `Darklang.Stdlib.List.SortByComparatorHelpers`, split from the interpreter's `stdlib/list.dark` |
| `stdlib/dict/__hamt.dark` | Native dictionary representation in `Darklang.Stdlib.Dict` |
| `stdlib/string/__unicode.dark`, `stdlib/string/__unicode/` | Unicode operations and generated lookup tables for `Darklang.Stdlib.String.__Unicode` |
| `prettyPrinter/runtimeTypes.dark` | `Darklang.PrettyPrinter.RuntimeTypes` and its nested `Dval` printer |
| `prettyPrinter/runtimeTypes/runtimeError.dark` | `Darklang.PrettyPrinter.RuntimeTypes.RuntimeError`, split from the interpreter's `prettyPrinter/runtimeError.dark` |
| `languageTools/packageManager/pickContext.dark` | `Darklang.LanguageTools.PackageManager.PickContext`, split from the interpreter's `languageTools/packageManager.dark` |
| `stdlib/cli/os.dark`, `stdlib/cli/architecture.dark` | `Darklang.Stdlib.Cli.OS` and `Darklang.Stdlib.Cli.Architecture`, split from the interpreter's `stdlib/cli/host.dark` |
| `stdlib/cli/stdin/reader.dark` | `Darklang.Stdlib.Cli.Stdin.Reader`, split from the interpreter's `stdlib/cli/stdin.dark` |
| `cli/terminal/size.dark`, `cli/terminal/color.dark` | `Darklang.Cli.Terminal` fragments from the interpreter's `cli/utils/terminal.dark` |
| `stdlib/altJson.dark` | `Darklang.Stdlib.AltJson`, from the interpreter's `stdlib/alt-json.dark` |
| `stdlib/json/__parseError.dark` | Compiler decoder path helpers for `Darklang.Stdlib.Json.ParseError`. The public types and formatter come from the interpreter's `stdlib/json.dark`. |

## Builtin counterparts

The compiler fragments are under `packages/darklang/stdlib/__builtin/`.
Interpreter paths are relative to the pinned interpreter checkout.

| Compiler fragment | Interpreter implementation |
|---|---|
| `__posix.dark` | `backend/src/Builtins/Builtins.Cli/Libs/Posix.fs` |
| `__terminal.dark` | `backend/src/Builtins/Builtins.Cli/Libs/Terminal.fs` and `backend/src/Builtins/Builtins.Cli/Libs/Stdin.fs` |
| `__console.dark` | `backend/src/Builtins/Builtins.Cli/Libs/Output.fs` |
| `__stdin.dark` | `backend/src/Builtins/Builtins.Cli/Libs/Stdin.fs` |
| `__buildInfo.dark` | `backend/src/Builtins/Builtins.Cli/Libs/Environment.fs` |
| `__executable.dark` | `backend/src/Builtins/Builtins.Cli/Libs/Directory.fs` |
| `__bytes.dark` | `backend/src/Builtins/Builtins.Pure/Libs/Bytes.fs` |
| `__httpClient.dark` | `backend/src/Builtins/Builtins.Http.Client/Libs/HttpClient.fs` |

See the [shared kernel library](kernel-stdlib.md) for syscall and runtime bridges.
