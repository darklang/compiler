# Current compiler port status

[How to read and update this ledger](../README.md).

Interpreter revision: `84aaabc91929ecb4bb0dd83afaecd45c9d9e0238`.

The complete corpus contains 510 source files. Items are counted from the parsed sources and [their annotations](../../../porting/upstream-annotations.tsv).

A run disposition means selected, not a passing execution receipt. Replacement contracts are checked independently.

| Area | Source dispositions |
| --- | --- |
| packages | 2,478 blocked, 5 excluded, 35 replace, 1,989 run |
| stdlib | 761 blocked, 911 replace, 834 run |
| tests | 65 blocked, 1,767 run, 1,321 xfail |

## Expected test failures

Verified AOT rejection contracts cover programs rejected under the compiler’s static rules; they are not unfinished support.
Missing support includes compiler bugs, unavailable dependencies and test-runner gaps. Counts describe source contracts; execution receipts remain separate.

Upstream bugs record interpreter behavior or test expectations that the compiler deliberately rejects as incorrect; they are separate from missing support.

| Class | Compile | Runtime | Total |
| --- | ---: | ---: | ---: |
| `aot-rejection` | 225 | 0 | 225 |
| `missing-support` | 1,015 | 81 | 1,096 |

| Class | Reason | Tests |
| --- | --- | ---: |
| `aot-rejection` | `aot-arity-error` | 12 |
| `aot-rejection` | `aot-invalid-field` | 16 |
| `aot-rejection` | `aot-invalid-key` | 6 |
| `aot-rejection` | `aot-match-error` | 26 |
| `aot-rejection` | `aot-name-error` | 11 |
| `aot-rejection` | `aot-type-error` | 154 |
| `missing-support` | `compiler-contract` | 3 |
| `missing-support` | `compiler-gap` | 142 |
| `missing-support` | `compiler-resource` | 2 |
| `missing-support` | `interpreter-fixture` | 1 |
| `missing-support` | `test-counter` | 7 |
| `missing-support` | `upstream-dependency` | 941 |

### Remaining support by source

A named test remains one case even when it contains several assertions.

| Source | Tests |
| --- | ---: |
| [packages/darklang/tests/cli/bashrc.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/bashrc.dark) | 2 |
| [packages/darklang/tests/cli/builtinGroups.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/builtinGroups.dark) | 4 |
| [packages/darklang/tests/cli/commandCompletions.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/commandCompletions.dark) | 9 |
| [packages/darklang/tests/cli/commandGroups.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/commandGroups.dark) | 3 |
| [packages/darklang/tests/cli/deleteModule.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/deleteModule.dark) | 7 |
| [packages/darklang/tests/cli/docsExamples.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/docsExamples.dark) | 2 |
| [packages/darklang/tests/cli/docsForAI.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/docsForAI.dark) | 7 |
| [packages/darklang/tests/cli/edit.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/edit.dark) | 7 |
| [packages/darklang/tests/cli/evalAndRun.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/evalAndRun.dark) | 21 |
| [packages/darklang/tests/cli/file.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/file.dark) | 2 |
| [packages/darklang/tests/cli/flags.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/flags.dark) | 3 |
| [packages/darklang/tests/cli/fnSaveIssues.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/fnSaveIssues.dark) | 1 |
| [packages/darklang/tests/cli/fnSaveLines.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/fnSaveLines.dark) | 2 |
| [packages/darklang/tests/cli/format.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/format.dark) | 6 |
| [packages/darklang/tests/cli/golden.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/golden.dark) | 2 |
| [packages/darklang/tests/cli/instance-tests.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/instance-tests.dark) | 5 |
| [packages/darklang/tests/cli/interactiveTests.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/interactiveTests.dark) | 4 |
| [packages/darklang/tests/cli/isolation.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/isolation.dark) | 12 |
| [packages/darklang/tests/cli/jsonShapes.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/jsonShapes.dark) | 10 |
| [packages/darklang/tests/cli/moduleParseErrors.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/moduleParseErrors.dark) | 2 |
| [packages/darklang/tests/cli/moduleSaveLines.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/moduleSaveLines.dark) | 5 |
| [packages/darklang/tests/cli/nearbyNames.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/nearbyNames.dark) | 1 |
| [packages/darklang/tests/cli/permissionsDisplay.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/permissionsDisplay.dark) | 2 |
| [packages/darklang/tests/cli/permissionsGrammar.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/permissionsGrammar.dark) | 19 |
| [packages/darklang/tests/cli/propagate.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/propagate.dark) | 1 |
| [packages/darklang/tests/cli/scripts.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/scripts.dark) | 12 |
| [packages/darklang/tests/cli/searchExactSeveral.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/searchExactSeveral.dark) | 1 |
| [packages/darklang/tests/cli/searchLimits.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/searchLimits.dark) | 2 |
| [packages/darklang/tests/cli/searchRanking.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/searchRanking.dark) | 11 |
| [packages/darklang/tests/cli/searchShallow.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/searchShallow.dark) | 2 |
| [packages/darklang/tests/cli/signaturesSeveral.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/signaturesSeveral.dark) | 4 |
| [packages/darklang/tests/cli/signaturesTraitCalls.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/signaturesTraitCalls.dark) | 2 |
| [packages/darklang/tests/cli/stdlibTypoRefused.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/stdlibTypoRefused.dark) | 2 |
| [packages/darklang/tests/cli/telemetry.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/telemetry.dark) | 1 |
| [packages/darklang/tests/cli/testSelection.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/testSelection.dark) | 2 |
| [packages/darklang/tests/cli/tests-tui.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/tests-tui.dark) | 24 |
| [packages/darklang/tests/cli/tests-workbench.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/tests-workbench.dark) | 4 |
| [packages/darklang/tests/cli/tests.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/tests.dark) | 20 |
| [packages/darklang/tests/cli/traceVerbs.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/traceVerbs.dark) | 19 |
| [packages/darklang/tests/cli/traces.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/traces.dark) | 29 |
| [packages/darklang/tests/cli/tracesRendering.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/tracesRendering.dark) | 12 |
| [packages/darklang/tests/cli/viewRawModule.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/viewRawModule.dark) | 4 |
| [packages/darklang/tests/cli/viewSeveral.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/viewSeveral.dark) | 3 |
| [packages/darklang/tests/cli/workbenchRepl.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/workbenchRepl.dark) | 1 |
| [packages/darklang/tests/cli/zshrc.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/cli/zshrc.dark) | 2 |
| [packages/darklang/tests/language/aliases.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/aliases.dark) | 2 |
| [packages/darklang/tests/language/apply.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/apply.dark) | 4 |
| [packages/darklang/tests/language/archivedSelf.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/archivedSelf.dark) | 1 |
| [packages/darklang/tests/language/basic.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/basic.dark) | 4 |
| [packages/darklang/tests/language/big.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/big.dark) | 1 |
| [packages/darklang/tests/language/collections.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/collections.dark) | 5 |
| [packages/darklang/tests/language/equality.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/equality.dark) | 2 |
| [packages/darklang/tests/language/errorTypeNames.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/errorTypeNames.dark) | 8 |
| [packages/darklang/tests/language/eself.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/eself.dark) | 2 |
| [packages/darklang/tests/language/fastOps.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/fastOps.dark) | 3 |
| [packages/darklang/tests/language/lambdas.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/lambdas.dark) | 5 |
| [packages/darklang/tests/language/letBindings.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/letBindings.dark) | 1 |
| [packages/darklang/tests/language/matchExpressions.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/matchExpressions.dark) | 6 |
| [packages/darklang/tests/language/operators.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/operators.dark) | 2 |
| [packages/darklang/tests/language/records.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/records.dark) | 7 |
| [packages/darklang/tests/language/runtimeToProgramTypes.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/runtimeToProgramTypes.dark) | 6 |
| [packages/darklang/tests/language/tailCalls.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/tailCalls.dark) | 2 |
| [packages/darklang/tests/language/traits.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/traits.dark) | 9 |
| [packages/darklang/tests/language/tupleLiterals.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/tupleLiterals.dark) | 2 |
| [packages/darklang/tests/language/unwrap.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/language/unwrap.dark) | 6 |
| [packages/darklang/tests/languageTools/atRestTypeChecker.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/atRestTypeChecker.dark) | 201 |
| [packages/darklang/tests/languageTools/builtinIntrospection.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/builtinIntrospection.dark) | 4 |
| [packages/darklang/tests/languageTools/formatter.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/formatter.dark) | 15 |
| [packages/darklang/tests/languageTools/live.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/live.dark) | 9 |
| [packages/darklang/tests/languageTools/opWalks.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/opWalks.dark) | 4 |
| [packages/darklang/tests/languageTools/parsedFileShape.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/parsedFileShape.dark) | 4 |
| [packages/darklang/tests/languageTools/parser/diagnostics.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/parser/diagnostics.dark) | 21 |
| [packages/darklang/tests/languageTools/parser/trees.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/parser/trees.dark) | 22 |
| [packages/darklang/tests/languageTools/perf.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/perf.dark) | 7 |
| [packages/darklang/tests/languageTools/pickLocation.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/pickLocation.dark) | 8 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripExprs.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripExprs.dark) | 29 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripFunctionDeclarations.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripFunctionDeclarations.dark) | 1 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripModuleDeclarations.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripModuleDeclarations.dark) | 1 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripSourceFiles.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripSourceFiles.dark) | 1 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripTestDeclarations.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripTestDeclarations.dark) | 1 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripTypeDeclarations.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripTypeDeclarations.dark) | 2 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripTypeReferences.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripTypeReferences.dark) | 3 |
| [packages/darklang/tests/languageTools/roundTrip/roundTripValueDeclarations.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/roundTrip/roundTripValueDeclarations.dark) | 3 |
| [packages/darklang/tests/languageTools/semanticTokenization.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/semanticTokenization.dark) | 9 |
| [packages/darklang/tests/languageTools/valueSearch.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/languageTools/valueSearch.dark) | 1 |
| [packages/darklang/tests/prettyPrinter/runtimeTypes.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/prettyPrinter/runtimeTypes.dark) | 14 |
| [packages/darklang/tests/scm/branchIdentity.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/branchIdentity.dark) | 4 |
| [packages/darklang/tests/scm/branches.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/branches.dark) | 10 |
| [packages/darklang/tests/scm/cli/branch.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/branch.dark) | 7 |
| [packages/darklang/tests/scm/cli/commit.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/commit.dark) | 6 |
| [packages/darklang/tests/scm/cli/conflicts.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/conflicts.dark) | 9 |
| [packages/darklang/tests/scm/cli/discard.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/discard.dark) | 5 |
| [packages/darklang/tests/scm/cli/history.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/history.dark) | 3 |
| [packages/darklang/tests/scm/cli/merge.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/merge.dark) | 7 |
| [packages/darklang/tests/scm/cli/propagation.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/propagation.dark) | 7 |
| [packages/darklang/tests/scm/cli/rebase.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/cli/rebase.dark) | 6 |
| [packages/darklang/tests/scm/conflicts.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/conflicts.dark) | 21 |
| [packages/darklang/tests/scm/draft.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/draft.dark) | 6 |
| [packages/darklang/tests/scm/lww.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/lww.dark) | 6 |
| [packages/darklang/tests/scm/propagation.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/propagation.dark) | 17 |
| [packages/darklang/tests/scm/referenceNames.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/referenceNames.dark) | 2 |
| [packages/darklang/tests/scm/removalConflicts.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/scm/removalConflicts.dark) | 5 |
| [packages/darklang/tests/stdlib/altJson.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/altJson.dark) | 7 |
| [packages/darklang/tests/stdlib/base16.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/base16.dark) | 5 |
| [packages/darklang/tests/stdlib/bytes.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/bytes.dark) | 11 |
| [packages/darklang/tests/stdlib/char.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/char.dark) | 2 |
| [packages/darklang/tests/stdlib/cli/dir.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/dir.dark) | 1 |
| [packages/darklang/tests/stdlib/cli/file.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/file.dark) | 5 |
| [packages/darklang/tests/stdlib/cli/posix.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/posix.dark) | 8 |
| [packages/darklang/tests/stdlib/cli/process.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/process.dark) | 7 |
| [packages/darklang/tests/stdlib/cli/sgr.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/sgr.dark) | 4 |
| [packages/darklang/tests/stdlib/cli/sys.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/sys.dark) | 2 |
| [packages/darklang/tests/stdlib/cli/widgets.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/cli/widgets.dark) | 6 |
| [packages/darklang/tests/stdlib/crypto.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/crypto.dark) | 10 |
| [packages/darklang/tests/stdlib/dateTime.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/dateTime.dark) | 21 |
| [packages/darklang/tests/stdlib/decimal.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/decimal.dark) | 6 |
| [packages/darklang/tests/stdlib/dict.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/dict.dark) | 33 |
| [packages/darklang/tests/stdlib/exec.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/exec.dark) | 3 |
| [packages/darklang/tests/stdlib/float32.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/float32.dark) | 5 |
| [packages/darklang/tests/stdlib/float64.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/float64.dark) | 11 |
| [packages/darklang/tests/stdlib/http.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/http.dark) | 4 |
| [packages/darklang/tests/stdlib/httpclient.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/httpclient.dark) | 3 |
| [packages/darklang/tests/stdlib/httpserver.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/httpserver.dark) | 2 |
| [packages/darklang/tests/stdlib/ints/bigInt.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/ints/bigInt.dark) | 5 |
| [packages/darklang/tests/stdlib/ints/int128.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/ints/int128.dark) | 1 |
| [packages/darklang/tests/stdlib/ints/int64.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/ints/int64.dark) | 2 |
| [packages/darklang/tests/stdlib/ints/uint128.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/ints/uint128.dark) | 1 |
| [packages/darklang/tests/stdlib/ints/uint8.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/ints/uint8.dark) | 1 |
| [packages/darklang/tests/stdlib/json.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/json.dark) | 18 |
| [packages/darklang/tests/stdlib/list.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/list.dark) | 19 |
| [packages/darklang/tests/stdlib/net.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/net.dark) | 2 |
| [packages/darklang/tests/stdlib/regex.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/regex.dark) | 6 |
| [packages/darklang/tests/stdlib/result.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/result.dark) | 1 |
| [packages/darklang/tests/stdlib/stream.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/stream.dark) | 2 |
| [packages/darklang/tests/stdlib/string.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/string.dark) | 8 |
| [packages/darklang/tests/stdlib/test.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/test.dark) | 4 |
| [packages/darklang/tests/stdlib/url.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/url.dark) | 13 |
| [packages/darklang/tests/stdlib/utf8.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/utf8.dark) | 1 |
| [packages/darklang/tests/stdlib/uuid.dark](https://github.com/darklang/dark/blob/84aaabc91929ecb4bb0dd83afaecd45c9d9e0238/packages/darklang/tests/stdlib/uuid.dark) | 1 |

| Kind | Items |
| --- | --- |
| function | 5,478 |
| implementation | 261 |
| named-test | 3,153 |
| trait | 22 |
| trait-method | 26 |
| type | 875 |
| val | 351 |

## Reasons

Tags are defined in [the glossary](../../../porting/compiler-reasons.json).

| Area | Tag | Items |
| --- | --- | --- |
| packages | `aot-type-error` | 10 |
| packages | `compiler-contract` | 15 |
| packages | `compiler-gap` | 18 |
| packages | `compiler-implementation` | 34 |
| packages | `constructor-identity` | 18 |
| packages | `container-adaptation` | 3 |
| packages | `runtime-reflection` | 5 |
| packages | `test-counter` | 1 |
| packages | `test-diagnostics` | 1 |
| packages | `upstream-dependency` | 2,413 |
| stdlib | `compiler-contract` | 114 |
| stdlib | `compiler-implementation` | 908 |
| stdlib | `compiler-timeout` | 1 |
| stdlib | `constructor-identity` | 2 |
| stdlib | `container-adaptation` | 490 |
| stdlib | `interpreter-intrinsic` | 1 |
| stdlib | `test-counter` | 2 |
| stdlib | `test-diagnostics` | 2 |
| stdlib | `upstream-dependency` | 152 |
| tests | `aot-arity-error` | 12 |
| tests | `aot-invalid-field` | 16 |
| tests | `aot-invalid-key` | 6 |
| tests | `aot-match-error` | 26 |
| tests | `aot-name-error` | 11 |
| tests | `aot-type-error` | 154 |
| tests | `compiler-contract` | 3 |
| tests | `compiler-crash` | 2 |
| tests | `compiler-gap` | 147 |
| tests | `compiler-leak` | 2 |
| tests | `compiler-resource` | 2 |
| tests | `compiler-timeout` | 2 |
| tests | `diagnostic-difference` | 3 |
| tests | `interpreter-fixture` | 48 |
| tests | `test-counter` | 7 |
| tests | `upstream-dependency` | 948 |

## Separate capability assessments

| Area | Assessments |
| --- | --- |
| features | 6 excluded, 9 missing, 1 partial, 199 supported |
| parser | 1 partial, 30 supported |
| builtins | 88 missing, 48 present, 233 unassessed |
