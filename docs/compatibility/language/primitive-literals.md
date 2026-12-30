# Primitive literal parity

Semantic comparison baseline: `darklang/dark@04fbe9dcc995c6188757d583e273cbd30a3e2d3d`.
The [source ledger](../../porting/README.md) owns current support and test dispositions.

The interpreter contract is anchored at backend/src/LibParser/Lexer.fs:31-135
(shared escape/scalar decoding), backend/src/LibParser/Lexer.fs (number and raw literals),
backend/src/LibParser/Parser.fs (minimum magnitudes and validation), and
LibExecution/RuntimeTypes.fs:941-966 (scalar Dval forms).

## Implemented syntax

`Int` is an alias for `Int64` in type annotations and type arguments.
A bare integer literal defaults to `Int64` when there is no expected integer
type. The `z` suffix selects arbitrary precision, so `9223372036854775808z`
is a valid `BigInt` even though it exceeds the maximum `Int`.
Hexadecimal and binary literals use `0x` and `0b`, with uppercase prefixes
also accepted. They use the same integer types and contextual typing as
decimal literals. For example, `0x10 + 0b11` evaluates to `19`,
`0xffu8` has type `UInt8`, and `-0x80s8` is the minimum `Int8`.
The lexer rejects invalid digits such as those in `0b102`. Fixed-width
integer suffixes follow the interpreter spelling, such as `s64` and `u8`.
A bare fraction can take a contextual `Float32` type. The `f64` suffix fixes
the type to `Float64`, so `1.5f64` fails where a `Float32` is required.
An unsuffixed fractional literal in a list takes the precision of a typed
sibling. For example, `[-0.0, Stdlib.Float32.fromBits(1)]` is `List<Float32>`.
In a generic call, a typed argument can also give an unsuffixed arithmetic
expression its precision. For example, if `limit` is `Float32`, then
`Stdlib.Test.equal(3.4028235e38 * 2.0, limit)` multiplies in `Float32`.

The fixed-width builtins also use the pinned interpreter names. For example,
`Builtin.int8ToInt64(-128s8)` sign-extends to `-128s64`, and
`Builtin.int64ToUInt8(-1s64)` reads the low byte and returns `255u8`.
The 128-bit word accessors and constructors use `UInt64` for each word.

String, Char, and interpolated literal text use the same scalar decoder.
Use `\u{H…}` for Unicode scalar escapes. For example, `"\u{1F600}"` is the same string as `"😀"`.
A digit may not follow `\0`. Triple-quoted strings and triple-quoted
interpolation preserve raw text. All literal text is normalized to NFC.
Focused acceptance and invalid-scalar coverage is in
`test/fixtures/e2e/literal_parity.e2e` and `test/fixtures/syntax/literals.syntax`.

Literal lowering remains in `src/passes/anf/lowering/AtomLowering.ml` and
`src/passes/anf/lowering/ExpressionLowering.ml`. The existing
src/frontend/ValueRendering.ml and src/passes/anf/PrintInsertion.ml paths remain the only
eval-boundary rendering implementation.

## Retained divergences

Float literals preserve the decimal precision specified in the source. After
conversion to binary64, rounding the exact stored value back to the source's
last specified decimal place must recover the exact written decimal value.
Both conversions use nearest, ties-to-even rounding. For example, `0.1` is
accepted, but `10000000000000001.0` and `0.10000000000000000` are rejected.
Trailing zeros specify precision; exponents shift its position. Overflow and
nonzero underflow to zero are errors. Negative zero and qualifying subnormals
are preserved. Validation and exponent-free normalization do not use host
formatting or impose an arbitrary source-exponent limit. The policy applies to
expression and pattern literals; runtime string parsing is unchanged.

This language change matches the interpreter implementation merged in
[darklang/dark#5985](https://github.com/darklang/dark/pull/5985).
The ledger pins that PR's merged head commit, preserving the existing source
inventory while including the float-literal changes.

The compiler lowers `Int128` and `UInt128` to managed fixed blocks containing
two `UInt64` limbs. It checks types at compile time.
