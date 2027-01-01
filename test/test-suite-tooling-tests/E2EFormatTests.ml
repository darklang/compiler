(*
   E2EFormatTests.ml - Unit tests for E2E DSL parsing

   Verifies parser behavior for multi-line E2E test forms used by upstream .dark files.
*)
[@@@warning "-4-42"]

open Dark_compiler
open E2EFormat
open E2ETestRunner

type testResult = (unit, string) result

let ( let* ) = Result.bind

let withTempFileNamed fileName contents operation =
  let directory = Filename.temp_file "dark-e2eformat-" "" in
  Unix.unlink directory;
  Unix.mkdir directory 0o700;
  let path = Filename.concat directory fileName in
  Fun.protect
    ~finally:(fun () ->
      if FileIO.exists path then Unix.unlink path;
      Unix.rmdir directory)
    (fun () ->
      let oc = open_out_bin path in
      Fun.protect
        ~finally:(fun () -> close_out oc)
        (fun () -> output_string oc contents);
      operation path)

let withTempFile contents operation =
  withTempFileNamed "test.dark" contents operation

let require condition message = if condition then Ok () else Error message

let oneNamed filename source expectation check =
  withTempFileNamed filename source (fun path ->
      match parseE2ETestFile path with
      | Error msg -> Error (expectation ^ ", but got error: " ^ msg)
      | Ok [ test ] -> check test
      | Ok tests ->
          Error
            ("Expected exactly 1 parsed test, got "
            ^ string_of_int (List.length tests)))

let one source expectation check = oneNamed "test.dark" source expectation check

let two source expectation check =
  withTempFile source (fun path ->
      match parseE2ETestFile path with
      | Error msg -> Error (expectation ^ ", but got error: " ^ msg)
      | Ok [ first; second ] -> check first second
      | Ok tests ->
          Error
            ("Expected exactly 2 parsed tests, got "
            ^ string_of_int (List.length tests)))

let value expected test =
  require
    (Option.map Text.trim test.expectedValueExpr = Some expected)
    ("Unexpected RHS parse: "
    ^ Option.value ~default:"None" test.expectedValueExpr)

let emptyPreamble test =
  require
    (Text.trim test.preamble = "")
    ("Expected empty preamble, got: " ^ test.preamble)

let errorMessage expected test =
  require
    (test.expectedErrorMessage = Some expected)
    ("Unexpected error message parse: "
    ^ Option.value ~default:"None" test.expectedErrorMessage)

let exitOne test =
  require
    (test.expectedExitCode = 1)
    ("Expected exit code 1, got " ^ string_of_int test.expectedExitCode)

let testParsesMultilineExpectationOnNextLine () =
  one
    "(if true then Builtin.crash(\"a\") else 0s64) =\n\
    \  error=\"Uncaught exception: a\"\n"
    "Expected multiline .dark-style test to parse" (fun test ->
      let* () =
        require
          (Text.contains test.source "Builtin.crash")
          ("Expected parsed source to contain runtime error expression, got: "
         ^ test.source)
      in
      let* () =
        require
          (test.expectedValueExpr = None)
          "Expected error= expectation to be parsed as error expectation"
      in
      let* () = exitOne test in
      errorMessage "Uncaught exception: a" test)

let testParsesSkipAttribute () =
  one "(if true then 1s64 else 2s64) = skip=\"temporarily unsupported\"\n"
    "Expected skip attribute test to parse" (fun test ->
      match test.skipReason with
      | Some "temporarily unsupported" -> Ok ()
      | Some reason ->
          Error
            ("Expected skip reason 'temporarily unsupported', got '" ^ reason
           ^ "'")
      | None -> Error "Expected skip reason to be parsed")

let testParsesIndentedMultilineDarkTestsInsideModule () =
  one
    "module Int64 =\n\
    \  (match 6s64 with\n\
    \   | 6s64 -> \"pass\"\n\
    \   | _ -> \"fail\") = \"pass\"\n"
    "Expected indented .dark multiline test to parse" (fun test ->
      let* () =
        require
          (test.source = "(match 6s64 with\n | 6s64 -> \"pass\"\n | _ -> \"fail\")")
          ("Unexpected parsed source: " ^ test.source)
      in
      let* () = value "\"pass\"" test in
      emptyPreamble test)

let testParsesMultilineWithInnerDoubleEquals () =
  withTempFile
    "(match 5s64 with\n\
    \ | x when (x + 1s64) == 6s64 -> true\n\
    \ | 5s64 -> false) =\n\
    \  true\n" (fun path ->
      match parseE2ETestFile path with
      | Error msg ->
          Error
            ("Expected multiline test with inner == to parse, but got error: "
           ^ msg)
      | Ok [ test ] -> value "true" test
      | Ok tests ->
          Error
            ("Expected exactly 1 parsed test, got "
            ^ string_of_int (List.length tests)))

let testParsesMultilineWithInnerLetBinding () =
  one
    "(let x = 4s64\n\
    \ match x with\n\
    \ | 1s64 | 2s64 | 3s64 | 4s64 -> \"pass\"\n\
    \ | _ -> \"fail\") = \"pass\"\n"
    "Expected multiline let-binding test to parse" (fun test ->
      let* () =
        require
          (Text.startsWith test.source " let x = 4s64")
          ("Unexpected parsed source: " ^ test.source)
      in
      let* () = value "\"pass\"" test in
      emptyPreamble test)

let testParsesIndentedMultilineLetWithoutModuleIndentLeak () =
  one
    "module GenericTypeArgsAreOK =\n\
    \  (let segments =\n\
    \    [ \"a\"; \"b\" ]\n\
    \  String.join(\"\", segments)) = \"ab\"\n"
    "Expected indented multiline let test to parse" (fun test ->
      let* () =
        require
          (test.source
         = " let segments =\n  [ \"a\"; \"b\" ]\nString.join(\"\", segments)")
          ("Unexpected parsed source: " ^ test.source)
      in
      let* () = value "\"ab\"" test in
      emptyPreamble test)

let testParsesExpectationWithKeywordInsideQuotedMessage () =
  one
    "module Errors =\n\
    \  (match \"nothing matches\" with\n\
    \   | \"not this\" -> \"fail\") = error=\"No matching case found for value \
     \\\"nothing matches\\\" in match expression\"\n"
    "Expected quoted-message expectation to parse" (fun test ->
      let* () = exitOne test in
      errorMessage
        "No matching case found for value \"nothing matches\" in match \
         expression"
        test)

let testParsesMultilineExpectationWithFunctionHeadAndNextLineArg () =
  one
    "(match 1s64 with\n\
    \ | 1s64 -> \"wrong number\") =\n\
    \  error=\"No matching case found\"\n"
    "Expected multiline function-head expectation to parse" (fun test ->
      let* () = exitOne test in
      let* () = errorMessage "No matching case found" test in
      emptyPreamble test)

let testParsesBareE2ERightHandSideAsValueExpression () =
  oneNamed "test.e2e" "2 + 3 = 5\n"
    "Expected bare .e2e RHS to parse as value expression" (fun test ->
      let* () = value "5" test in
      require
        (test.expectedStdout = None)
        "Expected no stdout expectation for bare RHS")

let testParsesIndentedRhsContinuationWithoutLeakingIntoPreamble () =
  two
    "(Stdlib.Option.Option.None |> Stdlib.Option.Option.Some) = \
     Stdlib.Option.Option.Some(\n\
    \  Stdlib.Option.Option.None)\n\
     (1s64) = 1s64\n"
    "Expected RHS continuation to parse" (fun first second ->
      let* () =
        value "Stdlib.Option.Option.Some(\n  Stdlib.Option.Option.None)" first
      in
      let* () = emptyPreamble first in
      let* () = emptyPreamble second in
      value "1s64" second)

let testParsesDottedRhsContinuationAfterBareIdentifierHead () =
  two
    "(let _ = 1s64 in 2s64) = Stdlib\n\
    \  .Option\n\
    \  .Option\n\
    \  .Some(2s64)\n\
     (3s64) = 3s64\n"
    "Expected dotted RHS continuation after bare identifier head"
    (fun first second ->
      let* () = value "Stdlib\n  .Option\n  .Option\n  .Some(2s64)" first in
      let* () = emptyPreamble first in
      let* () = emptyPreamble second in
      value "3s64" second)

let testParsesMultilinePipeBeforeSeparator () =
  one
    "(Stdlib.List.map_v0([ 1s64; 2s64 ], (fun x -> x + 1s64)))\n\
     |> Stdlib.List.length_v0 = 2s64\n"
    "Expected multiline pipe test to parse" (fun test ->
      let* () =
        require
          (Text.contains test.source "|> Stdlib.List.length_v0")
          ("Expected source to preserve pipe continuation, got: " ^ test.source)
      in
      let* () = value "2s64" test in
      emptyPreamble test)

let testParsesMultilineWithoutLeadingParen () =
  one "Ctor\n  { a = 1s64\n    b = 2s64 } = Ctor\n"
    "Expected multiline non-paren test to parse" (fun test ->
      let* () =
        require
          (Text.startsWith test.source "Ctor\n")
          ("Unexpected source parse: " ^ test.source)
      in
      let* () =
        require
          (Text.contains test.source "b = 2s64 }")
          ("Expected multiline record body in source, got: " ^ test.source)
      in
      let* () = value "Ctor" test in
      emptyPreamble test)

let testParsesMultilineListRhsContinuation () =
  two
    "module AccessDataInGenericField =\n\
    \  (Stdlib.DB.query(TestRecordWithGenericThing, (fun p -> p.name == \
     \"joe\"))) = [ RecordWithGenericThing\n\
    \                                                                                \
     { name =\n\
    \                                                                                    \
     \"joe\" } ]\n\
    \  (1s64) = 1s64\n"
    "Expected multiline list RHS continuation to parse" (fun first second ->
      let* () =
        value
          "[ RecordWithGenericThing\n\
          \                                                                                \
           { name =\n\
          \                                                                                    \
           \"joe\" } ]"
          first
      in
      let* () = emptyPreamble first in
      value "1s64" second)

let testParsesSingleLineDottedRhsWithoutConsumingNextTest () =
  two "module GetMany =\n  (1s64) = Stdlib.Option.Option.None\n\n  (2s64) = 2s64\n"
    "Expected single-line dotted RHS to parse without continuation"
    (fun first second ->
      let* () = value "Stdlib.Option.Option.None" first in
      value "2s64" second)

let testParsesMultilineDictExpectationWithoutPreambleLeakage () =
  two
    "module GetManyWithKeys =\n\
    \  (let one = 1s64\n\
    \   let two = 2s64\n\
    \   one) =\n\
    \    Dict\n\
    \      { one = 1s64\n\
    \        two = 2s64 }\n\n\
    \  (3s64) = 3s64\n"
    "Expected multiline Dict RHS to parse without preamble leakage"
    (fun first second ->
      let* () = value "Dict\n    { one = 1s64\n      two = 2s64 }" first in
      let* () = emptyPreamble first in
      let* () = value "3s64" second in
      emptyPreamble second)

let testParsesSqlErrorExpectationShorthand () =
  one
    "friendsError (fun p -> \"x\") = sqlerror=\"Incorrect type in String \
     \\\"x\\\"\"\n"
    "Expected sqlerror shorthand expectation to parse" (fun test ->
      let* () =
        require
          (test.expectedValueExpr = None)
          "Expected no value-expression RHS for sqlerror shorthand"
      in
      let* () = exitOne test in
      let* () =
        require
          (test.expectedStdout = Some "")
          "Expected stdout empty-string expectation for sqlerror shorthand"
      in
      require
        (test.expectedStderr = Some "Incorrect type in String \"x\"")
        "Expected stderr parse for sqlerror shorthand")

let testParsesEscapedBackslashBeforeNAsLiteralText () =
  oneNamed "test.e2e" "print \"ignored\" = stdout=\"\\\\n\"\n"
    "Expected escaped backslash-n stdout to parse" (fun test ->
      require
        (test.expectedStdout = Some "\\n")
        "Expected stdout to contain literal backslash-n")

let testParsesRepeatedProcessArgumentsInOrder () =
  oneNamed "test.e2e" "1 = 1 arg=\"100\" arg=\"two words\"\n"
    "Expected process arguments to parse" (fun test ->
      require
        (test.arguments = [ "100"; "two words" ])
        "Unexpected process arguments")

let preparedNamed source operation =
  withTempFileNamed "ordinary.e2e" source (fun path ->
      match parseE2ETestFile path with
      | Error msg ->
          Error ("Expected batch fixture to parse, but got error: " ^ msg)
      | Ok tests -> operation (List.filter_map tryPrepareBatchTest tests))

let parsesBatch source label =
  match WrittenParsing.parse Validation.Script source with
  | Error msg ->
      Error
        ("Generated " ^ label ^ " source did not parse: " ^ msg ^ "\n" ^ source)
  | Ok _ -> Ok ()

let validateBatch count () =
  preparedNamed "1s64 + 1s64 = 2s64\n" (function
    | [ prepared ] -> (
        let batch = buildBatchProgram (List.init count (fun _ -> prepared)) in
        match Validation.validate Validation.Script batch with
        | Ok _ -> Ok ()
        | Error issues ->
            Error
              (String.concat "\n"
                 (List.map
                    (fun (issue : Validation.issue) -> issue.Validation.message)
                    (NonEmptyList.toList issues))))
    | _ -> Error "Expected a batchable assertion")

let testParsesBatchBitmaskResults () =
  require
    (tryParseBatchBoolResults 3 "ignored output\n5\n"
    = Some [ true; false; true ])
    "Expected bitmask 5 to decode as [true; false; true]"

let testParsesMultiChunkBatchBitmaskResults () =
  match tryParseBatchBoolResults 65 "ignored output\n(2147483649, 2, 1)\n" with
  | Some values ->
      let indexes =
        List.mapi (fun index value -> (index, value)) values
        |> List.filter_map (fun (index, value) ->
            if value then Some index else None)
      in
      require
        (List.length values = 65 && indexes = [ 0; 31; 33; 64 ])
        "Expected selected result bits at [0; 31; 33; 64]"
  | None -> Error "Expected three result chunks to decode selected bits"

let testRejectsInvalidBatchBitmaskResults () =
  require
    (tryParseBatchBoolResults 3 "8\n" = None)
    "Expected out-of-range result bits to be rejected"

let testRejectsInvalidMultiChunkBatchBitmaskResults () =
  require
    (tryParseBatchBoolResults 65 "(0, 0)\n" = None
    && tryParseBatchBoolResults 65 "(0, 0, 2)\n" = None)
    "Expected invalid multi-chunk result vectors to be rejected"

let testDoesNotBatchTestsWithProcessInputs () =
  oneNamed "ordinary.e2e" "1 = 1 arg=\"100\"\n"
    "Expected process-input fixture to parse" (fun test ->
      require
        (tryPrepareBatchTest test = None)
        "Expected argument-bearing test to remain isolated")

let testDoesNotBatchIsolatedTests () =
  oneNamed "ordinary.e2e" "1 = 1 isolated=true\n"
    "Expected isolated fixture to parse" (fun test ->
      require
        (test.isolated && tryPrepareBatchTest test = None)
        "Expected explicitly isolated test to remain unbatched")

let testBatchesEqualityInsideExplicitResultBinding () =
  oneNamed "ordinary.e2e"
    "let identityInt (value: BigInt) : BigInt = value\n\
     identityInt(9223372036854775808z) = 9223372036854775808z\n"
    "Expected local-declaration fixture to parse" (fun test ->
      require
        (Option.is_some (tryPrepareBatchTest test))
        "Expected locally-declared equality to embed in an explicit result \
         binding")

let testCompileErrorDirectiveOverridesAnyUpstreamExpectation () =
  withTempFile
    "#compileerror=\"first compile failure\"\n\
     1s64 = 1s64\n\
     #compileerror=\"second compile failure\"\n\
     Builtin.crash \"runtime\" = error=\"runtime\"\n" (fun path ->
      match parseE2ETestFile path with
      | Ok [ first; second ]
        when first.errorExpectation = Some CompileError
             && first.expectedErrorMessage = Some "first compile failure"
             && first.expectedValueExpr = None
             && second.errorExpectation = Some CompileError
             && second.expectedErrorMessage = Some "second compile failure" ->
          Ok ()
      | Ok _ -> Error "Expected two compile-error overrides"
      | Error msg ->
          Error
            ("Expected #compileerror overrides to parse, but got error: " ^ msg))

let testCompileErrorExpectationRequiresCompileFailure () =
  one "1s64 = compileerror=\"compile failure\"\n"
    "Expected compileerror= to parse" (fun test ->
      let runtimeFailure = Ran (1, "", "compile failure", 0L, 0L)
      and compileFailure = CompileFailed (1, "compile failure", 0L) in
      match
        ( evaluateExpectations test runtimeFailure,
          evaluateExpectations test compileFailure )
      with
      | Error runtimeResult, Ok _
        when Text.contains runtimeResult.message
               "Expected compilation error but compilation succeeded" ->
          Ok ()
      | _ -> Error "Expected only CompileFailed to satisfy compileerror=")

let testRejectsDanglingCompileErrorDirective () =
  withTempFile "#compileerror=\"missing test\"\n" (fun path ->
      match parseE2ETestFile path with
      | Error msg
        when Text.contains msg "#compileerror must immediately precede a test"
        ->
          Ok ()
      | Error msg -> Error ("Unexpected dangling-directive error: " ^ msg)
      | Ok _ -> Error "Expected dangling #compileerror rejection")

let testCompilerAnnotationsPreserveInventory () =
  withTempFile
    "// @compiler blocked: test-counter\n\
     Unknown.first () = 1s64\n\
     // @compiler excluded: runtime-reflection\n\
     Unknown.second () = 2s64\n\
     3s64 = 3s64\n" (fun path ->
      let* tests = parseE2ETestFile path in
      match tests with
      | [ first; second; third ] ->
          require
            (first.skipReason = Some "blocked: test-counter"
            && second.skipReason = Some "excluded: runtime-reflection"
            && third.skipReason = None)
            "Per-test statuses leaked or tests disappeared"
      | _ -> Error "Annotated tests were not all discovered")

let testCompilerAnnotationUnknownTag () =
  withTempFile "// @compiler blocked: typo\n1s64 = 1s64" (fun path ->
      match parseE2ETestFile path with
      | Error message when Text.contains message "Unknown compiler reason tag"
        ->
          Ok ()
      | Error message -> Error message
      | Ok _ -> Error "Unknown reason tag was accepted")

let testCompilerAnnotationOverrideOrdering () =
  one
    "#compileerror=\"unknown\"\n\
     // @compiler excluded: runtime-reflection\n\
     Unknown.fn () = 1s64"
    "Expected annotation after an override" (fun test ->
      require
        (test.skipReason = Some "excluded: runtime-reflection"
        && test.errorExpectation = Some CompileError)
        "Override or annotation lost")

let testCompilerXfailConstraintRenumbering () =
  let diagnostic =
    {|Expected TTuple [TVar "t$constraint_-24174_0"; TVar "t$constraint_-24174_1"; TVar "t$constraint_-24176_0"], got TInt64|}
  in
  let renumbered =
    {|Expected TTuple [TVar "t$constraint_-24377_0"; TVar "t$constraint_-24377_1"; TVar "t$constraint_-24379_0"], got TInt64|}
  in
  one
    (Printf.sprintf
       "// @compiler xfail compile: %S class=aot-rejection reason=test-counter\n\
        Unknown.fn () = 1s64"
       diagnostic)
    "Expected compile xfail with generated constraint identifiers" (fun test ->
      let* () =
        require
          (Result.is_ok
             (evaluateExpectations test
                (CompileFailed (1, "module: " ^ renumbered, 0L))))
          "Renumbering generated declaration identifiers changed xfail matching"
      in
      require
        (List.for_all
           (fun run -> Result.is_error (evaluateExpectations test run))
           [
             CompileFailed
               ( 1,
                 {|Expected TTuple [TVar "t$constraint_-24377_0"; TVar "t$constraint_-24377_1"; TVar "t$constraint_-24377_0"], got TInt64|},
                 0L );
             CompileFailed
               ( 1,
                 {|Expected TTuple [TVar "t$constraint_-24377_0"; TVar "t$constraint_-24377_2"; TVar "t$constraint_-24379_0"], got TInt64|},
                 0L );
             CompileFailed (1, "Expected TBool, got TInt64", 0L);
             CompileFailed (1, "t$constraint_-123", 0L);
             CompileFailed (139, renumbered, 0L);
             Ran (1, "", renumbered, 0L, 0L);
           ])
        "Constraint normalization accepted different types, variables, phase \
         or a crash")

let testRuntimeXfailConstraintIdsRemainLiteral () =
  one
    "// @compiler xfail runtime: \"t$constraint_-24174_0\" \
     class=missing-support reason=test-counter\n\
     Unknown.fn () = 1s64"
    "Expected runtime xfail with literal diagnostic text" (fun test ->
      require
        (Result.is_ok
           (evaluateExpectations test
              (Ran (1, "", "t$constraint_-24174_0", 0L, 0L)))
        && Result.is_error
             (evaluateExpectations test
                (Ran (1, "", "t$constraint_-24377_0", 0L, 0L))))
        "Compile-time identifier normalization changed runtime diagnostic \
         matching")

let testCompilerXfailStrictness () =
  let check classification =
    one
      ("// @compiler xfail compile: \"known missing function\" class="
     ^ classification ^ " reason=test-counter\nUnknown.fn () = 1s64")
      "Expected compile xfail"
      (fun test ->
        let expected = CompileFailed (1, "known missing function", 0L) in
        let unrelated = CompileFailed (1, "unrelated failure", 0L) in
        let wrongPhase = Ran (1, "", "known missing function", 0L, 0L) in
        let passed = Ran (0, "true\n", "", 0L, 0L) in
        let* () =
          require
            (Result.is_ok (evaluateExpectations test expected))
            "Known failure was not accepted"
        in
        let* () =
          require
            (List.for_all
               (fun run -> Result.is_error (evaluateExpectations test run))
               [
                 unrelated;
                 wrongPhase;
                 passed;
                 CompileFailed (139, "known missing function", 0L);
               ])
            "Unexpected pass, error or phase satisfied xfail"
        in
        let negative =
          {
            test with
            errorExpectation = Some CompileError;
            expectedErrorMessage = Some "known missing function";
          }
        in
        let* () =
          require
            (Result.is_error (evaluateExpectations negative unrelated))
            "Quoted expected diagnostic satisfied xfail without actual evidence"
        in
        require
          (Option.is_none (tryPrepareBatchTest test))
          "Expected failure was batched")
  in
  let* () = check "missing-support" in
  let* () = check "aot-rejection" in
  check "upstream-bug"

let testCompilerErrorMessageOverride () =
  let check phase expected wrongPhase =
    one
      ("// @compiler error-message " ^ phase
     ^ ": \"compiler diagnostic\" reason=annotation-probe\n"
     ^ "Builtin.crash(\"compiler diagnostic\") = error=\"upstream diagnostic\"")
      "Expected compiler error-message override"
      (fun test ->
        require
          (Result.is_ok (evaluateExpectations test expected)
          && Result.is_error (evaluateExpectations test wrongPhase)
          && Result.is_error
               (evaluateExpectations test (Ran (0, "", "", 0L, 0L)))
          && Result.is_error
               (evaluateExpectations test
                  (Ran (139, "", "compiler diagnostic", 0L, 0L)))
          && Result.is_error
               (evaluateExpectations test (Ran (1, "", "unrelated", 0L, 0L)))
          && Result.is_error
               (evaluateExpectations test
                  (Ran (1, "", "compiler diagnostic\nleaks: 1\n", 0L, 0L)))
          && Option.is_none (tryPrepareBatchTest test))
          "Error-message override accepted a wrong phase, message, pass, \
           signal or leak")
  in
  let compile = CompileFailed (1, "compiler diagnostic", 0L) in
  let runtime = Ran (1, "", "compiler diagnostic", 0L, 0L) in
  let* () =
    withTempFile
      "// @compiler error-message runtime: \"compiler diagnostic\" \
       reason=annotation-probe\n\
       1s64 = 1s64" (fun path ->
        require
          (Result.is_error (parseE2ETestFile path))
          "Error-message annotation accepted a positive upstream test")
  in
  let* () = check "compile" compile runtime in
  check "runtime" runtime compile

let testCompilerRuntimeXfailStrictness () =
  let check classification =
    one
      ("// @compiler xfail runtime: \"known runtime failure\" class="
     ^ classification
     ^ " reason=annotation-probe\nBuiltin.crash(\"known runtime failure\") = 1s64"
      )
      "Expected runtime xfail"
      (fun test ->
        let expected = Ran (1, "", "known runtime failure", 0L, 0L) in
        let signal = Ran (139, "", "known runtime failure", 0L, 0L) in
        let wrongPhase = CompileFailed (1, "known runtime failure", 0L) in
        let leaked = Ran (1, "", "known runtime failure\nleaks: 1\n", 0L, 0L) in
        require
          (Result.is_ok (evaluateExpectations test expected)
          && Result.is_error (evaluateExpectations test signal)
          && Result.is_error (evaluateExpectations test leaked)
          && Result.is_error (evaluateExpectations test wrongPhase))
          "Runtime xfail accepted an unrelated phase or signal")
  in
  let* () = check "missing-support" in
  check "upstream-bug"

let testExpectedLanguageErrorIsNotAnXfail () =
  one
    "// @compiler xfail runtime: \"known runtime failure\" \
     class=missing-support reason=annotation-probe\n\
     Builtin.crash(\"known runtime failure\") = error=\"known runtime failure\""
    "Expected ordinary negative test" (fun test ->
      match
        evaluateExpectations test (Ran (1, "", "known runtime failure", 0L, 0L))
      with
      | Error failure when Text.contains failure.message "Unexpected pass" ->
          Ok ()
      | _ ->
          Error
            "A passing negative test incorrectly counted as an expected failure")

let testSourceFileGroupsPreserveAssertions () =
  one "1s64 = 1s64" "Expected a template assertion" (fun test ->
      let make file preamble name =
        { test with sourceFile = file; preamble; name }
      in
      let input =
        [|
          make "a.dark" "first" "a1";
          make "a.dark" "second" "a2";
          make "b.dark" "first" "b1";
          make "a.dark" "first" "a3";
        |]
      in
      let groups = sourceFileGroups input in
      let* () =
        require
          (List.map Array.length groups = [ 2; 1; 1 ])
          "File boundaries or preamble variants changed"
      in
      let* () =
        require
          (Array.concat groups = input)
          "Grouping lost, duplicated, reordered or modified assertions"
      in
      let* () =
        require (sourceFileGroups [||] = []) "Empty suite created a group"
      in
      require
        (sourceFileGroups [| test |] = [ [| test |] ])
        "Singleton suite changed")

let testImportedBatchOrder () =
  one "1s64 = 1s64" "Expected a template assertion" (fun test ->
      let make name isolated =
        { test with name; upstreamTestName = Some name; isolated }
      in
      let a = make "a" false and b = make "b" true in
      let c = make "c" false and d = make "d" true in
      let input = [| a; b; c; d |] in
      let* () =
        require
          (orderImportedFile ~batchSize:2 input = [| a; c; b; d |])
          "Isolated imports interrupted a batch or changed relative order"
      in
      require
        (orderImportedFile ~batchSize:1 input = [| a; b; c; d |])
        "Individual upstream trials changed discovery order")

let testPreservesLegacyModuleScopes () =
  two
    "module First =\n\
    \  val number = 40s64\n\
    \  First.number = 40s64\n\
     module Second =\n\
    \  val number = 2s64\n\
    \  number = 2s64\n"
    "Expected scoped legacy assertions" (fun first second ->
      let* () =
        require
          (first.modulePath = [ "First" ] && second.modulePath = [ "Second" ])
          "Legacy module paths were flattened"
      in
      let* () =
        require
          (Text.contains second.preamble "module First ="
          && Text.contains second.preamble "module Second =")
          "Legacy preamble lost module declarations"
      in
      match (tryPrepareBatchTest first, tryPrepareBatchTest second) with
      | Some a, Some b ->
          require
            (not (canBatchTogether a b))
            "Different module scopes shared a batch"
      | _ -> Error "Scoped equality assertions were not batch eligible")

let withImportedFile contents operation =
  withTempFile contents (fun path ->
      let directory = Filename.concat (Filename.dirname path) "upstream" in
      Unix.mkdir directory 0o700;
      let imported = Filename.concat directory "test.dark" in
      Unix.rename path imported;
      Fun.protect
        ~finally:(fun () ->
          Unix.rename imported path;
          Unix.rmdir directory)
        (fun () -> operation imported))

let testSharedDiscovery () =
  let contents =
    "\"a=b\" = \"a=b\"\ntest grouped = (\n  Stdlib.Test.pass ()\n)\n"
  in
  withImportedFile contents (fun path ->
      let* parsed =
        SourceInventory.parseWithTokens ~reasons:[ "test-counter" ] contents
      in
      let* sidecar = CompilerAnnotations.parseSidecar "" in
      let* tests = testsFromUpstream sidecar path parsed in
      let* standalone = parseE2ETestFile path in
      let* () =
        require
          (List.length tests = 2 && tests = standalone)
          "Shared discovery changed a mixed assertion and named test"
      in
      let* annotations =
        CompilerAnnotations.parseSidecar
          "test.dark\tgrouped\tblocked: test-counter"
      in
      let* annotated = testsFromUpstream annotations path parsed in
      let* () =
        match annotated with
        | [ assertion; named ] ->
            require
              (assertion.skipReason = None
              && named.skipReason = Some "blocked: test-counter")
              "A sidecar decision must apply only to its named test"
        | _ -> Error "Sidecar changed the number of tests"
      in
      let* again = testsFromUpstream sidecar path parsed in
      let* () =
        require (again = standalone)
          "Sidecar leaked into the compiler inventory"
      in
      Out_channel.with_open_bin path (fun file ->
          output_string file "2s64 = 2s64\n");
      let* edited = testsFromUpstream sidecar path parsed in
      let* disk = parseE2ETestFile path in
      require
        (List.length edited = 1 && edited = disk)
        "Edited upstream input must take precedence over embedded tests")

let testStaleSidecarWithoutTests () =
  let contents = "let identity (n: Int64) : Int64 = n\n" in
  withImportedFile contents (fun path ->
      let* parsed = SourceInventory.parseWithTokens ~reasons:[] contents in
      let* sidecar =
        CompilerAnnotations.parseSidecar "test.dark\tremoved\trun"
      in
      match testsFromUpstream sidecar path parsed with
      | Error message when Text.contains message "removed" -> Ok ()
      | _ -> Error "Missing item in a file without tests was not diagnosed")

let testCanonicalNamedResultReporter () =
  withImportedFile "test grouped = (\n  Stdlib.Test.pass ()\n)\n"
    (fun imported ->
      match parseE2ETestFile imported with
      | Error message -> Error message
      | Ok [ test ] ->
          let* () = parsesBatch test.source "imported named test reporter" in
          let* () =
            require
              (Text.contains test.source "Stdlib.Test.pass ()\n  )")
              "Named test body lost its closing parenthesis"
          in
          let* () =
            require
              (Text.contains test.source "Imported test failed")
              "Named test reporter lost the failure diagnostic"
          in
          require
            (Option.is_some (tryPrepareBatchTest test))
            "A named imported test could not share a compilation"
      | Ok _ -> Error "Expected exactly one canonical named test")

let tests =
  ("upstream discovery preserves tests and edits", testSharedDiscovery)
  :: ( "upstream discovery validates files without tests",
       testStaleSidecarWithoutTests )
  :: ( "canonical named result reporter parses and preserves the body",
       testCanonicalNamedResultReporter )
  :: [
       ( "compiler error-message overrides require the annotated phase and \
          diagnostic",
         testCompilerErrorMessageOverride );
       ( "compiler annotations preserve inventory",
         testCompilerAnnotationsPreserveInventory );
       ( "compiler annotations reject unknown reason tags",
         testCompilerAnnotationUnknownTag );
       ( "compiler annotations coexist with expectation overrides",
         testCompilerAnnotationOverrideOrdering );
       ( "compiler xfail requires the known compile failure",
         testCompilerXfailStrictness );
       ( "compiler xfail tolerates generated constraint renumbering",
         testCompilerXfailConstraintRenumbering );
       ( "runtime xfail constraint identifiers remain literal",
         testRuntimeXfailConstraintIdsRemainLiteral );
       ( "compiler xfail requires the known runtime failure",
         testCompilerRuntimeXfailStrictness );
       ( "passing negative tests cannot satisfy xfail",
         testExpectedLanguageErrorIsNotAnXfail );
       ("preserves legacy module scopes", testPreservesLegacyModuleScopes);
       ("isolated imports run after batch candidates", testImportedBatchOrder);
       ( "file context groups preserve every assertion",
         testSourceFileGroupsPreserveAssertions );
       ( "parses multiline expectation on next line",
         testParsesMultilineExpectationOnNextLine );
       ("parses skip attribute", testParsesSkipAttribute);
       ( "parses indented multiline .dark tests inside module",
         testParsesIndentedMultilineDarkTestsInsideModule );
       ( "parses multiline with inner double equals",
         testParsesMultilineWithInnerDoubleEquals );
       ( "parses multiline with inner let binding",
         testParsesMultilineWithInnerLetBinding );
       ( "parses indented multiline let without module indent leak",
         testParsesIndentedMultilineLetWithoutModuleIndentLeak );
       ( "parses expectation with keyword inside quoted message",
         testParsesExpectationWithKeywordInsideQuotedMessage );
       ( "parses multiline function-head expectation with next-line arg",
         testParsesMultilineExpectationWithFunctionHeadAndNextLineArg );
       ( "parses bare .e2e rhs as value expression",
         testParsesBareE2ERightHandSideAsValueExpression );
       ( "parses indented rhs continuation without preamble leakage",
         testParsesIndentedRhsContinuationWithoutLeakingIntoPreamble );
       ( "parses dotted rhs continuation after bare identifier head",
         testParsesDottedRhsContinuationAfterBareIdentifierHead );
       ( "parses multiline pipe before separator",
         testParsesMultilinePipeBeforeSeparator );
       ( "parses multiline without leading paren",
         testParsesMultilineWithoutLeadingParen );
       ( "parses multiline list rhs continuation",
         testParsesMultilineListRhsContinuation );
       ( "parses single-line dotted rhs without consuming next test",
         testParsesSingleLineDottedRhsWithoutConsumingNextTest );
       ( "parses multiline Dict rhs without preamble leakage",
         testParsesMultilineDictExpectationWithoutPreambleLeakage );
       ( "parses sqlerror shorthand expectation",
         testParsesSqlErrorExpectationShorthand );
       ( "parses escaped backslash before n as literal text",
         testParsesEscapedBackslashBeforeNAsLiteralText );
       ( "parses repeated process arguments in order",
         testParsesRepeatedProcessArgumentsInOrder );
       ("validates a full result word", validateBatch 32);
       ("validates a second partial result word", validateBatch 33);
       ("validates a large batch", validateBatch 220);
       ("parses batch bitmask results", testParsesBatchBitmaskResults);
       ( "parses multi-chunk batch bitmask results",
         testParsesMultiChunkBatchBitmaskResults );
       ( "rejects invalid batch bitmask results",
         testRejectsInvalidBatchBitmaskResults );
       ( "rejects invalid multi-chunk batch bitmask results",
         testRejectsInvalidMultiChunkBatchBitmaskResults );
       ( "does not batch tests with process inputs",
         testDoesNotBatchTestsWithProcessInputs );
       ( "does not batch explicitly isolated tests",
         testDoesNotBatchIsolatedTests );
       ( "batches equality inside explicit result binding",
         testBatchesEqualityInsideExplicitResultBinding );
       ( "compile-error directive overrides any upstream expectation",
         testCompileErrorDirectiveOverridesAnyUpstreamExpectation );
       ( "compile-error expectation requires compile failure",
         testCompileErrorExpectationRequiresCompileFailure );
       ( "rejects dangling compile-error directive",
         testRejectsDanglingCompileErrorDirective );
     ]
