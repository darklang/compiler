(* compile_macos_smoke.ml - Cross-compile the unsigned executable for macOS CI. *)
open Dark_compiler
module X = CompilationContexts

let require = function Ok value -> value | Error message -> failwith message

let () =
  let output =
    match Array.to_list Sys.argv with
    | [ _; output ] -> output
    | _ -> failwith "Usage: compile_macos_smoke OUTPUT"
  in
  let target = Platform.ARM64Backend Platform.MacOSARM64 in
  let stdlib = require (StdlibCompilation.buildStdlibFromSources target []) in
  let source : X.sourceUnit =
    {
      X.name = "macos-smoke.dark";
      purpose = NameSyntax.SourceUnitPurpose.Executable;
      source = "Builtin.printLine \"Darklang macOS smoke OK\"";
    }
  in
  let request : X.compileRequest =
    {
      X.context = X.StdlibOnly stdlib;
      mode = CompilerOptions.FullProgram;
      sources = NonEmptyList.singleton source;
      allowInternal = true;
      verbosity = 0;
      options = CompilerOptions.defaultOptions;
      packageValues = X.emptyPackageValueCatalog;
      packageManager = None;
      passTimingRecorder = None;
      session = None;
    }
  in
  let report = CompilerLibrary.compile request in
  let binary = require report.CompilerOptions.result in
  Out_channel.with_open_bin output (fun channel ->
      Out_channel.output_bytes channel binary)
