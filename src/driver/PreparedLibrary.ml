(* PreparedLibrary.ml - Produce and consume explicit standard-library build products. *)
let ( let* ) = Result.bind

type kind = Compiler | HostTests | ImportedTests

type progress = Stage of { stage : string; percent : int } | Ready

(* Where each stage starts, in percent of a cold preparation's time. *)
let stagePercent = function
  | "parse" -> 0
  | "type-check" -> 10
  | "convert" -> 11
  | "optimize" -> 39
  | "lower" -> 83
  | "write" -> 95
  | _ -> 0

let jsonLine started event =
  let fields =
    match event with
    | Stage { stage; percent } ->
        [ ("stage", `String stage); ("percent", `Int percent) ]
    | Ready -> [ ("stage", `String "ready"); ("percent", `Int 100) ]
  in
  Yojson.Safe.to_string
    (`Assoc
       (("type", `String "progress")
        :: ("task", `String "prepare-stdlib")
        :: fields
       @ [
           ( "elapsedMs",
             `Int (int_of_float ((Unix.gettimeofday () -. started) *. 1000.)) );
         ]))

let printJson () =
  let started = Unix.gettimeofday () in
  fun event -> prerr_endline (jsonLine started event)

(* Marshal is for trusted inputs only. Check both compatibility and integrity
   before decoding. The executable contains all embedded library sources. *)
let header kind target =
  let flavor =
    match kind with
    | Compiler -> "compiler"
    | HostTests -> "host"
    | ImportedTests -> "imported"
  in
  String.concat " "
    [
      "dark-stdlib";
      Platform.targetName target;
      flavor;
      Digest.to_hex (Digest.file Sys.executable_name);
    ]
  ^ "\n"

let protect path operation =
  try operation () with
  | Sys_error message | Failure message | Invalid_argument message ->
      Error ("Prepared stdlib " ^ path ^ ": " ^ message)
  | End_of_file -> Error ("Truncated prepared stdlib: " ^ path)

let read kind target path : (CompilationContexts.stdlibResult, string) result =
  protect path (fun () ->
      In_channel.with_open_bin path (fun channel ->
          let expected = header kind target in
          if really_input_string channel (String.length expected) <> expected
          then Error ("Incompatible prepared stdlib: " ^ path)
          else
            let offset = pos_in channel in
            let length = in_channel_length channel - offset - 16 in
            if length <= 0 then Error ("Truncated prepared stdlib: " ^ path)
            else
              let actual = Digest.channel channel length in
              if not (Digest.equal actual (Digest.input channel)) then
                Error ("Damaged prepared stdlib: " ^ path)
              else (
                seek_in channel offset;
                Ok (Marshal.from_channel channel))))

let write kind target path (library : CompilationContexts.stdlibResult) =
  protect path (fun () ->
      let temporary, channel =
        Filename.open_temp_file ~mode:[ Open_binary ]
          ~temp_dir:(Filename.dirname path) "dark-stdlib-" ".partial"
      in
      Fun.protect
        ~finally:(fun () ->
          close_out_noerr channel;
          if Sys.file_exists temporary then Sys.remove temporary)
        (fun () ->
          let prefix = header kind target in
          output_string channel prefix;
          Marshal.to_channel channel library [];
          flush channel;
          let digest =
            In_channel.with_open_bin temporary (fun input ->
                seek_in input (String.length prefix);
                Digest.channel input (-1))
          in
          Digest.output channel digest;
          close_out channel;
          Sys.rename temporary path;
          Ok ()))

let stage progress name =
  progress (Stage { stage = name; percent = stagePercent name })

let build ?decisions ?recorder progress kind target =
  StdlibCompilation.buildStdlibWithTrace ~progress:(stage progress)
    ~testParts:(kind <> Compiler) ~withTests:(kind = ImportedTests) ?decisions
    target recorder

let prepare ?(progress = ignore) ?decisions kind target path =
  let* library = build ?decisions progress kind target in
  (* Release front-end and allocation scratch space before Marshal allocates
     its sharing table for the entire library. *)
  Gc.compact ();
  stage progress "write";
  let* () = write kind target path library in
  progress Ready;
  Ok ()

let compile ?(progress = ignore) ?decisions ?recorder kind target input =
  let* library =
    match input with
    | None -> build ?decisions ?recorder progress kind target
    | Some path -> read kind target path
  in
  progress Ready;
  Ok library
