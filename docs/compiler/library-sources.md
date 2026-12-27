# Embedded library source inventory

[`library-sources.list`](../../library-sources.list) lists every compiler
replacement and supplemental source in build order.
[`porting/upstream-sources.list`](../../porting/upstream-sources.list) lists the
imported sources at the revision in [`porting/sources.yaml`](../../porting/sources.yaml).
The [porting ledger](../porting/README.md) tracks which upstream declarations the
compiler selects or replaces.

## Source mappings

The paths below are relative to `packages/darklang/`. See the
[standard-library layout](source-organization.md#standard-library-layout) for
naming and placement conventions.

| Compiler source | Module or origin |
|---|---|
| `stdlib/__types.dark` | Compiler representations of the root `Uuid`, `Float32`, and `Decimal` types |
| `stdlib/__noModule.dark`, `stdlib/__print.dark` | Functions declared directly in `Darklang.Stdlib` |
| `stdlib/__builtin.dark`, `stdlib/__builtin/` | Compiler implementations of interpreter `Builtin` functions. The `__bytes.dark` fragment corresponds to `backend/src/Builtins/Builtins.Pure/Libs/Bytes.fs` in the interpreter. |
| `stdlib/list/__skewList.dark`, `stdlib/list/__listArray.dark` | Native representations in `Darklang.Stdlib.List` |
| `stdlib/list/sortByComparatorHelpers.dark` | `Darklang.Stdlib.List.SortByComparatorHelpers`, split from the interpreter's `stdlib/list.dark` |
| `stdlib/dict/__hamt.dark` | Native dictionary representation in `Darklang.Stdlib.Dict` |
| `stdlib/string/__unicode.dark`, `stdlib/string/__unicode/` | Unicode operations and generated lookup tables for `Darklang.Stdlib.String.__Unicode` |
| `prettyPrinter/runtimeTypes/runtimeError.dark` | `Darklang.PrettyPrinter.RuntimeTypes.RuntimeError`, split from the interpreter's `prettyPrinter/runtimeError.dark` |
| `languageTools/packageManager/pickContext.dark` | `Darklang.LanguageTools.PackageManager.PickContext`, split from the interpreter's `languageTools/packageManager.dark` |
| `cli/terminal/size.dark`, `cli/terminal/color.dark` | `Darklang.Cli.Terminal` fragments from the interpreter's `cli/utils/terminal.dark` |
