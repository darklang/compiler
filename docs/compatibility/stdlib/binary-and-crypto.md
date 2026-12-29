# Bytes, Base64, Crypto, and X509 parity

Semantic comparison baseline: `darklang/dark@0b3888d8e4f30d48ecd738f5cbe5cc2b8d958460`.
The [source ledger](../../porting/README.md) owns current support and test dispositions.

## Public contract

`Bytes` is the only binary runtime type. It is an immutable, managed handle with
the existing length/data/padding/refcount allocation layout. Strings and Bytes
have distinct source and IR ownership identities even though their variable-size
allocation shapes are deliberately similar.

| Name | Exact signature |
| --- | --- |
| `Bytes.empty` | `Bytes` value |
| `Bytes.length` | `Bytes -> Int64` |
| `Bytes.concatAll` | `List<Bytes> -> Bytes` |
| `Bytes.slice` | `Bytes -> Int64 -> Int64 -> Result<Bytes, Bytes.IndexError>` |
| `Bytes.getAt` | `Bytes -> Int64 -> Result<UInt8, Bytes.ReadOutOfRange>` |
| `Bytes.toList` | `Bytes -> List<UInt8>` |
| `Bytes.fromList` | `List<UInt8> -> Bytes` |
| `Base16.encode` | `Bytes -> String` |
| `Base16.decode` | `String -> Result<Bytes, String>` |
| `Utf8.decode` | `Bytes -> Result<String, String>` |
| `Utf8.encode` | `String -> Bytes` |
| `Base64.decode` | `String -> Result<Bytes, String>` |
| `Base64.encode` | `Bytes -> String` |
| `Base64.urlEncode` | `Bytes -> String` |
| `Crypto.md5` | `Bytes -> Bytes` |
| `Crypto.sha256` | `Bytes -> Bytes` |
| `Crypto.sha384` | `Bytes -> Bytes` |
| `Crypto.sha256hmac` | `Bytes -> Bytes -> Bytes` (key, then data) |
| `Crypto.sha1hmac` | `Bytes -> Bytes -> Bytes` (key, then data) |
| `X509.pemCertificatePublicKey` | `String -> Result<String, String>` |

All constructors and transformations return fresh handles, including empty
`concat`, `slice`, codec results, and list/string conversions. Rebinding or
passing a `Bytes` value preserves its handle. `Bytes.empty` is the one immortal canonical
empty handle. Equality compares handles: two fresh equal payloads are unequal,
the same rebound handle is equal, and repeated `Bytes.empty` references are
equal. Container equality applies that rule recursively. Native value rendering
is the interpreter spelling `<Blob: ephemeral>` and does not reveal bytes or a
process-local address.

## Bounds and failures

| Operation | Observable behavior |
| --- | --- |
| `Bytes.slice` | Reads from start through the exclusive end. Invalid bounds return `Error(Bytes.IndexError)`. |
| `Bytes.concatAll` | Preserves list and byte order. |
| `Base16.encode` | Uppercase hexadecimal. |
| `Base16.decode` | Reports an odd digit count or the first invalid hexadecimal character. |
| `Utf8.decode` | Reports the first invalid UTF-8 byte sequence and its index. |
| `Base64.decode` | Accept standard/URL alphabets, padding, unpadded 2/3-character tails, and permissive unused bits. Reject all whitespace, illegal characters, length 1 modulo 4, excessive/nonterminal padding, and return only `Not a valid base64 string`. |
| `Base64.encode`, `urlEncode` | Always padded; URL encoding substitutes `-` and `_`. |
| `X509.pemCertificatePublicKey` | Select only a `CERTIFICATE` PEM block; reject malformed Base64/definite DER, truncated lengths, private keys, CSRs, and unsupported shapes as `No certificates`. Preserve the complete SubjectPublicKeyInfo TLV and emit 64-character PEM lines plus a trailing newline. |

## Implementation boundary

The compiler embeds the pinned Bytes source. Its length, search, slice, and
list builtins use the native buffers in `Stdlib.__Bytes`. That private module
also supplies the length-based clamped slice used by compiler internals.

## Source evidence and probes

Interpreter public wrappers are pinned at
`packages/darklang/stdlib/bytes.dark`, `base64.dark`, `crypto.dark`, and
`x509.dark`. Runtime behavior is pinned at
`backend/src/Builtins/Builtins.Pure/Libs/Blob.fs`, `Base64.fs`, `Crypto.fs`,
and `X509.fs`; identity and rendering come from
`backend/src/LibExecution/RuntimeTypes.fs`,
`backend/src/Builtins/Builtins.Pure/Libs/NoModule.fs`, and
`packages/darklang/prettyPrinter/runtimeTypes.dark`. Pinned behavior fixtures
are `packages/darklang/stdlib/*` plus `backend/tests/Tests/Blob.Tests.fs`.

Compiler type/value registration is in `src/AST.ml` and
`src/DarkStdlib.ml`. Name resolution and equality admission are in
`src/frontend/WrittenChecking.ml`; value lowering, structural equality, and Blob
ownership flow through `src/passes/anf/AST_to_SSA.ml`, ANF/MIR/LIR, reference-count
insertion, and both native backends. Native implementations are in
`packages/darklang/stdlib/__bytes.dark`, `base64.dark`, `crypto.dark`, and `x509.dark`.

The focused executable probes live in `test/fixtures/e2e/blob.e2e`, `x509.e2e`,
the local `test/fixtures/e2e/upstream/stdlib/{bytes,base64,crypto}.dark` fixtures,
and the pinned `upstream/packages/darklang/tests/stdlib/x509.dark` suite.
Current selection is recorded beside imported source items.
