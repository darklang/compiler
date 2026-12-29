(* Run native regressions with bounded subprocess lifetimes and private files. *)
let require condition message = if not condition then failwith message
let contains = Dark_compiler.Text.contains
let read path = In_channel.with_open_bin path In_channel.input_all

let write path text =
  Out_channel.with_open_bin path (fun oc -> output_string oc text)

let lines path = In_channel.with_open_text path In_channel.input_lines

let temporary action =
  let cwd = Sys.getcwd () in
  match
    Bos.OS.Dir.with_tmp "dark-regression-%s"
      (fun dir () ->
        Sys.chdir (Fpath.to_string dir);
        Fun.protect ~finally:(fun () -> Sys.chdir cwd) action)
      ()
  with
  | Ok () -> ()
  | Error (`Msg message) -> failwith message

let run ?(timeout = 30) ?(input = "") ?(code = 0) file args =
  let command = String.concat " " (file :: args) in
  match
    ProcessCapture.captureWithInputAndEnvironment file args []
      (Bytes.of_string input) (timeout * 1000)
  with
  | Error message -> failwith (command ^ ": " ^ message)
  | Ok (status, out, err) ->
      require (status = code)
        (Printf.sprintf "%s exited %d, expected %d\n%s%s" command status code
           out err);
      (out, err)

let stdoutOf ?timeout ?input file args =
  let out, err = run ?timeout ?input file args in
  require (err = "") (file ^ ": " ^ err);
  out

let libraryPath = "library.bin"

let compilerInputs =
  [ "--prepared-stdlib"; libraryPath; "--cache-dir"; "cache" ]

let dark ?code compiler args =
  let args =
    match args with
    | "--batch" :: rest -> ("--batch" :: compilerInputs) @ rest
    | _ -> compilerInputs @ args
  in
  run ~timeout:300 ?code compiler args

let compile compiler flags name text =
  let path = name ^ ".dark" in
  write path text;
  ignore (dark compiler (("-q" :: flags) @ [ path; "-o"; name ]));
  "./" ^ name

(* A manifest keeps each executable independent while the compiler loads the
   library once. Expression items print their result, like --emit-result. *)
type program = Source of string * string | Expression of string * string

let batch ?code compiler flags programs =
  let item program =
    let kind, name, source =
      match program with
      | Source (name, source) -> ("source", name, source)
      | Expression (name, source) -> ("expression", name, source)
    in
    let path = name ^ ".dark" in
    write path source;
    `Assoc
      [
        ("kind", `String kind);
        ("name", `String name);
        ("source", `String path);
        ("output", `String name);
      ]
  in
  Yojson.Safe.to_file "manifest.json" (`List (List.map item programs));
  dark ?code compiler
    ([ "--batch"; "-q"; "--manifest"; "manifest.json" ] @ flags)

let stop pid =
  match Unix.waitpid [ Unix.WNOHANG ] pid with
  | 0, _ ->
      Unix.kill pid Sys.sigkill;
      ignore (Unix.waitpid [] pid)
  | _ -> ()
  | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()

let await seconds what poll =
  let start = Mtime_clock.counter () in
  let rec loop () =
    match poll () with
    | Some value -> value
    | None ->
        if
          Mtime.Span.to_float_ns (Mtime_clock.count start)
          > float_of_int seconds *. 1e9
        then failwith ("Timed out waiting for " ^ what);
        Unix.sleepf 0.005;
        loop ()
  in
  loop ()

let wait pid =
  await 30 "child exit" (fun () ->
      match Unix.waitpid [ Unix.WNOHANG ] pid with
      | 0, _ -> None
      | _, status -> Some status)
