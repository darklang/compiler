# Darklang Compiler

A native OCaml compiler for Darklang. It emits macOS and Linux executables
for ARM64 and x86-64 directly, without an external assembler or linker.

Start with the [documentation index](docs/index.md). It routes CLI use,
development environment, contributor workflow, verification, architecture,
features, compatibility, benchmarks, and agent guidance to their canonical
sources.

The compiler runs an eight-pass pipeline from source to native binary. See the
[compiler overview](docs/compiler/overview.md) and
[pipeline reference](docs/compiler/pipeline.md) for its design and pass
contracts.
