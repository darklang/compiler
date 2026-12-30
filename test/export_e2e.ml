(* Export a process E2E case for both macOS architectures. *)
open Dark_compiler
open E2EFormat

let ( let* ) = Result.bind

let launchSpec (test : e2eTest) stdout stderr : Yojson.Safe.t =
  let text value = `String (Utf8.utf8 value) in
  `Assoc
    [
      ("arguments", `List (List.map text test.arguments));
      ( "environment",
        `Assoc
          (List.map
             (fun (name, value) -> (Utf8.utf8 name, text value))
             test.environment) );
      ( "stdin",
        match test.stdin with Closed -> `Null | Bytes value -> text value );
      ("stdout", text stdout);
      ("stderr", text stderr);
      ("exit", `Int test.expectedExitCode);
    ]

let writeCase stdlib (test : e2eTest) stdout stderr output =
  let* plan = E2ETestRunner.planFile stdlib [| test |] None in
  let* suite = E2ETestRunner.compileFile plan None in
  let key = E2ETestRunner.preambleContextKeyForTest test in
  let* stdlib, preamble =
    match
      E2ETestRunner.PreambleContextMap.find_opt key
        suite.E2ETestRunner.preambleContexts
    with
    | Some context -> Ok context
    | None -> Error ("Missing compiled preamble for " ^ test.sourceFile)
  in
  (* dyld requires read-execute text. Leak instrumentation stores its
     writable counter in the Mach-O text segment. *)
  let* binary =
    E2ETestRunner.exportE2ETest stdlib preamble
      { test with disableLeakCheck = true }
  in
  let* () = Binary_Generation_MachO.writeUnsignedToFile output binary in
  Yojson.Safe.to_file (output ^ ".json") (launchSpec test stdout stderr);
  Ok ()

let export fixture directory =
  let* tests = E2EFormat.parseE2ETestFile fixture in
  let* test, stdout, stderr =
    match tests with
    | [
     ({
        expectedStdout = Some stdout;
        expectedStderr = Some stderr;
        expectedValueExpr = None;
        errorExpectation = None;
        skipReason = None;
        _;
      } as test);
    ]
      when test.outputMatch = ExactBytes
           && test.compilerDisposition = CompilerAnnotations.Run ->
        Ok (test, stdout, stderr)
    | _ -> Error "Expected one runnable E2E case with exact stdout and stderr"
  in
  (* The fixture and optimized library SSA are common to both exports.
     Only target lowering and the executable depend on the architecture. *)
  let* lower = StdlibCompilation.prepareStdlib StdlibCompilation.Tests None in
  let write target =
    let* shared = lower target in
    let* stdlib = StdlibCompilation.forLocalTests shared in
    let output = Filename.concat directory (Platform.targetName target) in
    writeCase stdlib test stdout stderr output
  in
  let* () = write (Platform.ARM64Backend Platform.MacOSARM64) in
  write Platform.MacOSX86_64

let () =
  let result =
    match Sys.argv with
    | [| _; fixture; directory |] -> export fixture directory
    | _ -> Error "Usage: export_e2e FIXTURE OUTPUT_DIRECTORY"
  in
  match result with
  | Ok () -> ()
  | Error error ->
      prerr_endline error;
      exit 1
