(*
   TestRunnerArgsTests.ml - Unit tests for test runner CLI argument parsing.
   Covers behavior owned by the native test runner entrypoint rather than the shell wrapper.
*)
open TestRunnerArgs

type testResult = (unit, string) result

let expectEqual expected actual =
  if actual = expected then Ok ()
  else Error "Expected value differs from actual value"

let testTimingsJsonParsesPath () =
  Result.bind
    (parseTimingsJsonArg [| "--timings-json=/tmp/timings.json" |])
    (expectEqual (Some "/tmp/timings.json"))

let testTimingsJsonRejectsEmptyPath () =
  match parseTimingsJsonArg [| "--timings-json=" |] with
  | Error "--timings-json requires a non-empty path" -> Ok ()
  | Error _ | Ok _ -> Error "Expected invalid timings JSON path"

let testCodegenProfileJsonParsesPath () =
  Result.bind
    (parseCodegenProfileJsonArg
       [| "--codegen-profile-json=/tmp/codegen.json" |])
    (expectEqual (Some "/tmp/codegen.json"))

let testE2EBatchSizeParsesBoundedSize () =
  Result.bind
    (parseE2EBatchSizeArg [| "--e2e-batch-size=8192" |])
    (expectEqual 8192)

let testE2EBatchSizeDefaultsToBatching () =
  Result.bind (parseE2EBatchSizeArg [||]) (expectEqual defaultE2EBatchSize)

let testE2EBatchSizeRejectsInvalidValues () =
  let results =
    List.map
      (fun value -> parseE2EBatchSizeArg [| "--e2e-batch-size=" ^ value |])
      [ "0"; "8193"; "many" ]
  in
  if List.for_all Result.is_error results then Ok ()
  else Error "Expected invalid E2E batch sizes to fail"

let testShardParsesOneBasedSlice () =
  Result.bind (parseShardArg [| "--shard=2/4" |]) (expectEqual (Some (1, 4)))

let testShardRejectsInvalidValues () =
  let results =
    List.map
      (fun value -> parseShardArg [| "--shard=" ^ value |])
      [ "0/4"; "5/4"; "4"; "1/2/3"; "a/b" ]
  in
  if List.for_all Result.is_error results then Ok ()
  else Error "Expected invalid shards to fail"

let testShardsCoverEachIndexOnce () =
  let shards = List.init 3 (fun k -> Some (k, 3)) in
  if
    List.for_all
      (fun index ->
        List.length (List.filter (fun shard -> inShard shard index) shards) = 1)
      (List.init 20 Fun.id)
  then Ok ()
  else Error "Expected every index in exactly one shard"

let testTargetDefaultsToHost () =
  Result.bind (parseTargetArg [||]) (expectEqual Host)

let testTargetParsesLinuxX86_64 () =
  Result.bind
    (parseTargetArg [| "--target=linux-x86_64" |])
    (expectEqual (Explicit Dark_compiler.Platform.LinuxX86_64))

let testTargetParsesLinuxArm64 () =
  Result.bind
    (parseTargetArg [| "--target=linux-arm64" |])
    (expectEqual
       (Explicit
          (Dark_compiler.Platform.ARM64Backend
             Dark_compiler.Platform.LinuxARM64)))

let testTargetRejectsUnsupportedAndDuplicateValues () =
  let results =
    List.map parseTargetArg
      [
        [| "--target=macos-arm64" |];
        [| "--target=host"; "--target=linux-x86_64" |];
      ]
  in
  if List.for_all Result.is_error results then Ok ()
  else Error "Expected invalid test target selections to fail"

let tests =
  [
    ("timings JSON parses path", testTimingsJsonParsesPath);
    ("timings JSON rejects empty path", testTimingsJsonRejectsEmptyPath);
    ("codegen profile JSON parses path", testCodegenProfileJsonParsesPath);
    ("E2E batch size parses a bounded size", testE2EBatchSizeParsesBoundedSize);
    ("E2E batch size defaults to batching", testE2EBatchSizeDefaultsToBatching);
    ( "E2E batch size rejects invalid values",
      testE2EBatchSizeRejectsInvalidValues );
    ("shard parses a one-based slice", testShardParsesOneBasedSlice);
    ("shard rejects invalid values", testShardRejectsInvalidValues);
    ("shards cover each index once", testShardsCoverEachIndexOnce);
    ("test target defaults to host", testTargetDefaultsToHost);
    ("test target parses Linux x86_64", testTargetParsesLinuxX86_64);
    ("test target parses Linux ARM64", testTargetParsesLinuxArm64);
    ( "test target rejects unsupported and duplicate values",
      testTargetRejectsUnsupportedAndDuplicateValues );
  ]
