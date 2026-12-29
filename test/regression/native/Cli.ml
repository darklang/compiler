(* Production command-line behavior that cannot be observed in an E2E expression. *)
[@@@warning "-4-42"]

open Support
open Dark_compiler

let copy source dest =
  write dest (read source);
  Unix.chmod dest 0o700

let linux =
  match Platform.detectHostTarget () with
  | Ok (Platform.ARM64Backend Platform.LinuxARM64 | Platform.LinuxX86_64) ->
      true
  | Ok (Platform.ARM64Backend Platform.MacOSARM64 | Platform.MacOSX86_64) ->
      false
  | Error error -> failwith error

let progress output =
  String.split_on_char '\n' output
  |> List.filter (fun line -> line <> "")
  |> List.map (fun line ->
      Yojson.Safe.from_string line
      |> Yojson.Safe.Util.member "stage"
      |> Yojson.Safe.Util.to_string)

let standalone compiler =
  let version = stdoutOf compiler [ "--version" ] in
  let build =
    String.split_on_char '\n' version
    |> List.find_map (fun line ->
        if String.starts_with ~prefix:"Build: " line then
          Some (String.sub line 7 (String.length line - 7))
        else None)
  in
  let dependencies =
    if linux then stdoutOf "readelf" [ "-d"; compiler ]
    else stdoutOf "otool" [ "-L"; compiler ]
  in
  List.iter
    (fun lib -> require (not (contains dependencies lib)) ("Linked " ^ lib))
    [ "libsqlite3"; "libgmp" ];
  copy compiler "dark";
  let isolated command =
    [ "-i"; "HOME=" ^ Sys.getcwd (); "PATH=/no-tools"; command ]
  in
  require
    (stdoutOf "env" (isolated "./dark" @ [ "--version" ]) = version)
    "Copied compiler version";
  let _, stages =
    run ~timeout:1800 "env"
      (isolated "./dark" @ [ "prepare"; "--verbose=json"; "-o"; libraryPath ])
  in
  require
    (progress stages
    = [
        "parse"; "type-check"; "convert"; "optimize"; "lower"; "write"; "ready";
      ])
    stages;
  write "unicode.dark"
    {|let length = Stdlib.String.length("hé🚀") in
Stdlib.Int64.toString(length) + "|" + Builtin.getBuildHash ()|};
  let _, stages =
    run ~timeout:300 "env"
      (isolated "./dark" @ compilerInputs
      @ [
          "--verbose=json";
          "--allow-internal";
          "-q";
          "--emit-result";
          "unicode.dark";
          "-o";
          "unicode";
        ])
  in
  require (progress stages = [ "ready" ]) stages;
  require
    (not (Sys.file_exists "cache"))
    "Unexpected cache for offline compilation";
  match build with
  | None -> failwith "No build hash in version"
  | Some hash ->
      require
        (stdoutOf "env" (isolated "./unicode") = "3|" ^ hash ^ "\n")
        "Standalone Unicode and build hash"

(* Explicit inputs are mandatory and read-only, even on failure. *)
let invalidLibrary compiler =
  let path = "broken.bin" in
  let reject () =
    let _, err =
      run ~code:1 compiler
        [ "--prepared-stdlib"; path; "-q"; "-e"; "1s64"; "-o"; "rejected" ]
    in
    require (contains err path && not (Sys.file_exists "rejected")) err
  in
  reject ();
  require (not (Sys.file_exists path)) "Rebuilt missing stdlib";
  let truncated =
    In_channel.with_open_bin libraryPath (fun input ->
        really_input_string input 1024)
  in
  write path truncated;
  reject ();
  require (read path = truncated) "Replaced damaged stdlib"

(* Local and imported tests share helpers. CLI clients see only the application library. *)
let libraryScope compiler =
  let names, stages = dark compiler [ "--builtins"; "--verbose=json" ] in
  require (progress stages = [ "ready" ]) stages;
  require (List.mem "printLine" (String.split_on_char '\n' names)) names;
  let helper = "Darklang.Stdlib.Float64.Tests.nan" in
  let out, err =
    dark ~code:1 compiler [ "-q"; "-e"; helper ^ "()"; "-o"; "helper" ]
  in
  require
    (contains (out ^ err) helper && not (Sys.file_exists "helper"))
    (out ^ err)

let manifests compiler =
  List.iter
    (fun (bad, reason) ->
      write "bad.json" bad;
      let _, err =
        dark ~code:1 compiler [ "--batch"; "-q"; "--manifest"; "bad.json" ]
      in
      require (contains err reason) err)
    [
      ("null", "must contain a JSON array");
      ("[]", "must contain at least one item");
      ("[null]", "item 1 must be an object");
      ( {|[{"kind":"source","name":"example","source":42,"output":"out"}]|},
        "source must be a non-empty string" );
      ( {|[{"kind":"source","name":"example","source":"input.dark"}]|},
        "output must be a non-empty string" );
    ];
  let _, err = dark ~code:1 compiler [ "--reads"; "reads"; "-e"; "1s64" ] in
  require (contains err "--reads requires --package-server") err;
  let out, _ =
    dark compiler
      [
        "--check";
        "Stdlib.List.map";
        "Stdlib.List.sort";
        "Stdlib.min";
        "Stdlib.String.length";
      ]
  in
  require
    (out
   = {|Stdlib.List.map: compiles at <Int64, Int64>
Stdlib.List.sort: compiles at <Int64>
Stdlib.min: compiles at <Int64>
Stdlib.String.length: compiles
|}
    )
    out

(* Use the system ELF reader as an independent consumer of the symbol table. *)
let symbols path =
  let header = stdoutOf "readelf" [ "-h"; path ] in
  let fields line = String.split_on_char ' ' line |> List.filter (( <> ) "") in
  let rec section = function
    | ".text" :: "PROGBITS" :: addr :: _ :: size :: _ ->
        let start = Int64.of_string ("0x" ^ addr) in
        Some (start, Int64.add start (Int64.of_string ("0x" ^ size)))
    | _ :: rest -> section rest
    | [] -> None
  in
  let first, last =
    match
      stdoutOf "readelf" [ "-SW"; path ]
      |> String.split_on_char '\n'
      |> List.find_map (fun line -> section (fields line))
    with
    | Some range -> range
    | None -> failwith "No ELF text section"
  in
  let table = stdoutOf "readelf" [ "-sW"; path ] in
  let addresses =
    String.split_on_char '\n' table
    |> List.filter_map (fun line ->
        match fields line with
        | [ _; address; size; "FUNC"; "GLOBAL"; _; _; name ]
          when List.mem name [ "_start"; "count"; "twice" ] ->
            let address = Int64.of_string ("0x" ^ address)
            and size = int_of_string size in
            require
              (address >= first
              && Int64.add address (Int64.of_int size) <= last
              && size > 0
              && size mod 4 = 0
              && Int64.rem address 4L = 0L)
              ("Invalid function range: " ^ line);
            if name = "_start" then
              require
                (contains header (Printf.sprintf "0x%Lx" address))
                "Wrong entry";
            Some (name, address)
        | _ -> None)
  in
  require
    (List.sort String.compare (List.map fst addresses)
     = [ "_start"; "count"; "twice" ]
    && List.length (List.sort_uniq Int64.compare (List.map snd addresses)) = 3)
    "Missing or aliased ELF function symbols"

let note compiler =
  let note = "darkc 97241c7\nentry Me.Tools.wc 3fa9c1d2\n" in
  write "note" note;
  List.iter
    (fun (flags, expected) ->
      let binary =
        compile compiler
          ("--disable-opt-inline" :: flags)
          "answer"
          {|
let count(n: Int64): Int64 =
  if n == 0 then 0 else 1 + count(n - 1)
let twice(n: Int64): Int64 = n * 2
Stdlib.printLine("answer " + Stdlib.Int64.toString(twice(count(21))))
|}
      in
      require
        (ExecutableNote.read (Bytes.of_string (read binary)) = expected)
        "CLI executable note";
      require (stdoutOf binary [] = "answer 42\n") "Noted executable failed";
      if
        Platform.detectHostTarget ()
        = Ok (Platform.ARM64Backend Platform.LinuxARM64)
      then symbols binary)
    [ ([], None); ([ "--note"; "note" ], Some note) ];
  let out, err =
    dark ~code:1 compiler
      [
        "--verbose=json";
        "--note";
        "absent";
        "-e";
        "1s64 +";
        "-o";
        "missing-note";
      ]
  in
  require
    (contains (out ^ err) "Reading the note failed"
    && (not (contains err "prepare-stdlib"))
    && not (Sys.file_exists "missing-note"))
    (out ^ err)

let profile compiler =
  let source =
    {|
let double(x: Int64): Int64 = x * 2

let echo(left: Int64): Int64 =
  if left == 0 then 0
  else
    let line = Stdlib.Cli.Stdin.readLine() in
    let _ = Stdlib.printLine(line + " " + Stdlib.Int64.toString(double(left))) in
    1 + echo(left - 1)

let run(): Int64 =
  let read = echo(3) in
  read + Stdlib.List.length(Stdlib.List.map([1, 2], fun x -> double(x)))

run()
|}
  in
  let input = "one\ntwo\nthree\n" in
  let plain = compile compiler [] "plain" source in
  let out = stdoutOf ~input plain [] in
  require
    (out = "one 6\ntwo 4\nthree 2\n" && not (Sys.file_exists "profiles"))
    "Plain program output";
  let binary =
    compile compiler [ "--profile"; "profiles" ] "profiled" source
    |> Unix.realpath
  in
  let actual, err = run ~input binary [ "a b" ] in
  require (actual = out) "Profiling changed stdout";
  let file =
    match Sys.readdir "profiles" with
    | [| file |] -> "profiles/" ^ file
    | _ -> failwith "Expected one profile"
  in
  require (contains err file) err;
  let open Yojson.Safe.Util in
  let calls key value slice =
    slice |> member "fns" |> to_list
    |> List.fold_left
         (fun n fn ->
           if member key fn = `String value then n + to_int (member "calls" fn)
           else n)
         0
  in
  match lines file |> List.map (fun line -> Yojson.Safe.from_string line) with
  | meta :: slices ->
      require
        (member "build" meta = `String "compiled"
        && member "command" meta = `String (binary ^ " a b"))
        "Profile command";
      require
        (List.map (member "input") slices
        = List.map (fun s -> `String s) [ ""; "line"; "line"; "line" ])
        "Expected one slice per line";
      List.iter
        (fun s ->
          List.iter
            (fun kind ->
              require
                (calls "kind" kind s = to_int (member (kind ^ "Calls") s))
                ("Wrong " ^ kind ^ " total"))
            [ "package"; "builtin" ])
        slices;
      List.iter
        (fun (name, expected) ->
          require
            (List.map (calls "fn" name) slices = expected)
            ("Calls must be counted on return: " ^ name))
        [
          ("Darklang.Stdlib.Cli.Stdin.readLine", [ 0; 1; 1; 1 ]);
          ("echo", [ 0; 0; 0; 4 ]);
          ("run", [ 0; 0; 0; 1 ]);
        ];
      require
        (List.exists (fun s -> to_int (member "allocBytes" s) > 0) slices)
        "Empty allocation profile"
  | [] -> failwith "Empty profile"

let executable compiler =
  let flags = [ "--allow-internal"; "--leak-check"; "--emit-result" ] in
  let path =
    compile compiler flags "identity"
      {|let ready = Builtin.__launchWord(Builtin.__executableState (), 0s64) in
let cached = Builtin.__cachedExecutablePath () in
let _ = Stdlib.Cli.Dir.setCurrent("/") in
let first = Builtin.runtimeExecutablePath () in
let second = Stdlib.Cli.Sys.currentExecutablePath () in
let small = if Builtin.runtimeTargetOS () == "darwin" then first else Builtin.__linuxExecutablePath(1s64) in
// Darwin has no AT_EXECFN fallback when argv[0] is forged and PATH is unusable.
let fallbackMatches = match cached with | Some(path) -> path == first | None -> Builtin.runtimeTargetOS () == "darwin" in
if ready == 1s64 && fallbackMatches && first == second && first == small && first == Builtin.runtimeExecutablePath () then first
else Builtin.crash("Executable path results differ")
|}
  in
  let check path argv0 =
    let fd =
      Unix.openfile "report" [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
    in
    let pid =
      Fun.protect
        ~finally:(fun () -> Unix.close fd)
        (fun () ->
          Unix.create_process_env path [| argv0 |] [| "PATH=/no-tools" |]
            Unix.stdin fd fd)
    in
    let status =
      Fun.protect ~finally:(fun () -> stop pid) (fun () -> wait pid)
    in
    require
      (status = Unix.WEXITED 0 && read "report" = Unix.realpath path ^ "\n")
      ("Executable identity: " ^ path ^ " " ^ read "report")
  in
  let dir =
    List.fold_left
      (fun parent _ ->
        let dir = Filename.concat parent (String.make 75 'x') in
        Unix.mkdir dir 0o700;
        dir)
      (Sys.getcwd ()) [ 1; 2; 3; 4 ]
  in
  let copied = dir ^ "/copied-é-🚀" and renamed = dir ^ "/renamed" in
  copy path copied;
  check copied "misleading";
  Unix.rename copied renamed;
  check renamed "misleading";
  Unix.symlink renamed "launch-link";
  check "./launch-link" "misleading";
  check "./launch-link" "launch-link";
  check path path;
  Unix.mkdir "first" 0o700;
  Unix.mkdir "second" 0o700;
  write "first/program" "not executable";
  copy path "second/program";
  Unix.symlink "second/program" "relative-link";
  Unix.symlink "loop" "loop";
  let source =
    Printf.sprintf
      {|let root = %S in
let expected = Some (root + "/second/program") in
Builtin.__selectExecutableFallback(root + "/second/program", "/missing", "/", None) == expected &&
Builtin.__selectExecutableFallback("/missing", "./relative-link", root, None) == expected &&
Builtin.__selectExecutableFallback("", "program", root, Some(root + "/first:" + root + "/second")) == expected &&
Builtin.__selectExecutableFallback("", "relative-link", root, Some(":/missing")) == expected &&
Builtin.__resolveExecutableCandidate(root + "/loop", "/") == None &&
Builtin.__resolveExecutableCandidate(root + "/second", "/") == None &&
Builtin.__selectExecutableFallback("", "missing", "/", None) == None
|}
      (Sys.getcwd ())
  in
  let fallback = compile compiler flags "fallback" source in
  require (stdoutOf fallback [] = "true\n") "Executable fallback selection"

let dumpSSA compiler =
  ignore
    (dark compiler
       [
         "--dump-ssa";
         "--dump-ir-output=program.ssa";
         "-e";
         "2s64 + 3s64";
         "-o";
         "ssa-program";
       ]);
  let dump = read "program.ssa" in
  require (contains dump "=== SSA (") "Expected a high-level SSA dump";
  let _, error = dark ~code:1 compiler [ "--dump-anf"; "-e"; "5s64" ] in
  require (contains error "--dump-anf") "Expected the removed option to fail"

let test compiler =
  standalone compiler;
  dumpSSA compiler;
  invalidLibrary compiler;
  libraryScope compiler;
  manifests compiler;
  note compiler;
  if linux then profile compiler;
  executable compiler
