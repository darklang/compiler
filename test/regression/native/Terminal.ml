(* Host-only checks for real file descriptors, termios and passwd identity.
   Redirected input and environment-only behavior belong in E2E fixtures. *)
[@@@warning "-4-42"]

open Support

external openPty : unit -> Unix.file_descr * Unix.file_descr
  = "dark_test_openpty"

external setSize : Unix.file_descr -> int -> int -> unit = "dark_test_set_size"
external resize : int -> unit = "dark_test_resize"

let programs =
  [
    ( "identity",
      {|let home = match Stdlib.Cli.Env.home () with | Some(path) -> "some:" + path | None -> "none" in
let _ = Stdlib.print (Stdlib.Int64.toString (Builtin.syscallGetuid ()) + "|" + Stdlib.Bool.toString (Stdlib.Cli.Sys.isRoot ()) + "|" + home) in
0s64|}
    );
    ( "session",
      {|let facts = Stdlib.Cli.Tui.TerminalSupport.currentFacts () in
let report = $"{Stdlib.Bool.toString(facts.inputIsTerminal)}|{Stdlib.Bool.toString(facts.outputIsTerminal)}|{facts.terminalName}|{Stdlib.Bool.toString (Stdlib.Cli.Stdin.isInteractive ())}|{Stdlib.Bool.toString (Darklang.Cli.Terminal.colorEnabled ())}" in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(report))) in
0s64|}
    );
    ( "size",
      {|let (columns, rows) = Darklang.Cli.Terminal.getSize () in
let _ = Stdlib.print (Stdlib.Int64.toString(columns) + "|" + Stdlib.Int64.toString(rows)) in 0s64|}
    );
    ( "key",
      {|let k = Builtin.stdinReadKey () in
let report = $"{Stdlib.Cli.Stdin.KeyRead.toString(k)}|{k.keyChar}|{Stdlib.Int64.toString(k.repeat)}" in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(report))) in
0s64|}
    );
    ( "keys",
      {|let (a, pending) = Stdlib.Cli.Stdin.readKey (Stdlib.Cli.Stdin.Input.nothing ()) in
let (b, _) = Stdlib.Cli.Stdin.readKey(pending) in
let report = $"{Stdlib.Cli.Stdin.KeyRead.toString(a)}:{Stdlib.Int64.toString(a.repeat)}|{Stdlib.Cli.Stdin.KeyRead.toString(b)}:{Stdlib.Int64.toString(b.repeat)}" in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(report))) in
0s64|}
    );
    ( "input",
      {|let a = Builtin.stdinReadInput(-1s64) in
let b = Builtin.stdinReadInput(-1s64) in
let c = Builtin.stdinReadInput(200s64) in
let report = $"{Stdlib.Blob.toHex(a)}|{Stdlib.Blob.toHex(b)}|{Stdlib.Blob.toHex(c)}" in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(report))) in
0s64|}
    );
    ( "raw",
      {|let _ = Builtin.ioTerminalMode(0s64, true, Stdlib.Option.Option.None) in
let show (r: Stdlib.Result.Result<Blob, Int64>) : String = match r with | Ok(b) -> Stdlib.Blob.toHex(b) | Error(e) -> "E" + Stdlib.Int64.toString(e) in
let ready (r: Stdlib.Result.Result<Blob, Int64>) : String = match r with | Ok(b) -> (if Stdlib.String.endsWith((Stdlib.Blob.toHex(b)), "0000") then "-" else "+") | Error(e) -> "E" + Stdlib.Int64.toString(e) in
let p = Builtin.syscallPoll([(0z, 1s64)], -1s64) in
let a = Builtin.syscallRead(0z, 4096s64) in
let q = Builtin.syscallPoll([(0z, 1s64)], -1s64) in
let b = Builtin.syscallRead(0z, 1s64) in
let c = Builtin.syscallRead(0z, 4096s64) in
let d = Builtin.syscallPoll([(0z, 1s64)], 50s64) in
let _ = Builtin.ioTerminalMode(0s64, false, Stdlib.Option.Option.None) in
let report = ready(p) + show(a) + "|" + ready(q) + show(b) + "|" + show(c) + "|" + ready(d) in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(report))) in
0s64|}
    );
    ( "rawresize",
      {|let _ = Builtin.ioTerminalMode(0s64, true, Stdlib.Option.Option.None) in
let a = Builtin.syscallPoll([(0z, 1s64)], -1s64) in
let _ = Builtin.ioTerminalMode(0s64, false, Stdlib.Option.Option.None) in
let report = (match a with | Ok(_) -> "ready" | Error(e) -> "E" + Stdlib.Int64.toString(e)) in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(report))) in
0s64|}
    );
    ( "secret",
      {|let value = Stdlib.Cli.Stdin.readSecret () in
let _ = Stdlib.Cli.Posix.fdWrite((Stdlib.Cli.Posix.Fd { __fd = 2z }), (Stdlib.String.toBlob(value))) in
0s64|}
    );
    ( "ask",
      {|let answer = Stdlib.Cli.UI.Prompt.ask("Name?") in
Stdlib.printLine(match answer with | None -> "none" | Some(text) -> "some:" + text)|}
    );
    ( "confirm",
      {|let answer = Stdlib.Cli.UI.Prompt.confirm("Continue?") in
Stdlib.printLine(Stdlib.Bool.toString(answer))|}
    );
    ( "select",
      {|let answer = Stdlib.Cli.UI.Prompt.select("Pick", ["alpha", "beta"]) in
Stdlib.printLine(match answer with | None -> "none" | Some(text) -> "some:" + text)|}
    );
    ( "all",
      {|let value = Stdlib.Cli.Stdin.readAll () |> Stdlib.Result.withDefault("") in
let _ = Builtin.print(value) in
0s64|}
    );
    ( "held",
      {|let _ = Builtin.ioTerminalMode(1s64, true, (Stdlib.Option.Option.Some (Stdlib.String.toBlob("<bye>")))) in
let _ = Builtin.syscallPoll([(0z, 1s64)], -1s64) in
0s64|}
    );
    ( "heldexit",
      {|let _ = Builtin.ioTerminalMode(1s64, true, (Stdlib.Option.Option.Some (Stdlib.String.toBlob("<bye>")))) in
0s64|}
    );
    ( "heldcrash",
      {|let _ = Builtin.ioTerminalMode(1s64, true, (Stdlib.Option.Option.Some (Stdlib.String.toBlob("<bye>")))) in
let zero = Stdlib.List.length([1s64]) - 1s64 in
1s64 / zero|}
    );
    ("invalid", {|let _ = Builtin.stdinReadExactly(-1s64) in 0s64|});
    ("overflow", {|let _ = Builtin.stdinReadExactly(2147483648s64) in 0s64|});
  ]

let prepare compiler =
  let files =
    List.concat_map
      (fun (name, src) ->
        let path = name ^ ".dark" in
        write path src;
        [ path; name ])
      programs
  in
  ignore
    (dark compiler
       ([ "--batch"; "--allow-internal"; "--leak-check"; "-q"; "--" ] @ files))

let identity () =
  let uid = Unix.getuid () in
  let home =
    lines "/etc/passwd"
    |> List.find_map (fun entry ->
        match String.split_on_char ':' entry with
        | _ :: _ :: id :: _ :: _ :: home :: _ when id = string_of_int uid ->
            Some ("some:" ^ home)
        | _ -> None)
    |> Option.value ~default:"none"
  in
  let user = if uid = 0 then "unprivileged" else "root" in
  let actual =
    stdoutOf "env" [ "-i"; "USER=" ^ user; "LOGNAME=" ^ user; "./identity" ]
  in
  require
    (actual = Printf.sprintf "%d|%b|%s" uid (uid = 0) home)
    ("UID and passwd fallback: " ^ actual)

let withPty ?(setup = ignore) f =
  let master, slave = openPty () in
  Unix.set_close_on_exec master;
  Unix.set_close_on_exec slave;
  Fun.protect
    ~finally:(fun () ->
      Unix.close slave;
      Unix.close master)
    (fun () ->
      setup slave;
      let initial = Unix.tcgetattr slave in
      let result = f master slave in
      require
        (Unix.tcgetattr slave = initial)
        "Terminal attributes were not restored";
      result)

let withFile name f =
  let fd =
    Unix.openfile name
      [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_TRUNC; Unix.O_CLOEXEC ]
      0o600
  in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)

let drain master =
  let buffer = Bytes.create 4096 in
  let rec loop acc =
    match Unix.select [ master ] [] [] 0. with
    | [], _, _ -> acc
    | _ ->
        let n = Unix.read master buffer 0 4096 in
        if n = 0 then acc else loop (acc ^ Bytes.sub_string buffer 0 n)
  in
  loop ""

let launch ?(env = [||]) name input out err act =
  let path = "./" ^ name in
  let pid = Unix.create_process_env path [| path |] env input out err in
  Fun.protect
    ~finally:(fun () -> stop pid)
    (fun () ->
      act pid;
      wait pid)

let descriptors () =
  withPty (fun _ input ->
      withPty (fun master out ->
          withPty (fun _ err ->
              withFile "regular" (fun file ->
                  let session stdin stdout color expected =
                    let env = [| "TERM=term-λ"; "NO_COLOR=" ^ color |] in
                    let status =
                      withFile "report" (fun report ->
                          launch ~env "session" stdin stdout report ignore)
                    in
                    let actual = read "report" in
                    require
                      (status = Unix.WEXITED 0 && actual = expected)
                      ("Terminal facts: " ^ actual)
                  in
                  session input file "" "true|false|term-λ|true|false";
                  session file out "" "false|true|term-λ|true|true";
                  session input out "0" "true|true|term-λ|true|false";
                  session file file "" "false|false|term-λ|false|false";
                  let size stdin stdout stderr expected =
                    let env = [| "COLUMNS=999"; "LINES=888" |] in
                    Unix.ftruncate file 0;
                    ignore (Unix.lseek file 0 Unix.SEEK_SET);
                    let status =
                      launch ~env "size" stdin stdout stderr ignore
                    in
                    let actual =
                      if stdout = out then drain master else read "regular"
                    in
                    require
                      (status = Unix.WEXITED 0 && actual = expected)
                      ("Terminal size: " ^ actual)
                  in
                  setSize input 101 31;
                  setSize out 202 42;
                  setSize err 303 53;
                  size input out err "202|42";
                  setSize out 202 0;
                  size input out err "101|31";
                  size file file err "303|53";
                  setSize input 40000 65535;
                  size input file file "40000|65535"))))

(* Prompts use canonical input and stderr. Disable echo and newline translation
   so the bytes read from the master come only from the program. *)
let setupPrompt slave =
  let mode = Unix.tcgetattr slave in
  Unix.tcsetattr slave Unix.TCSANOW
    Unix.
      {
        mode with
        c_opost = false;
        c_icanon = true;
        c_echo = false;
        c_echonl = false;
        c_veof = '\004';
      }

let answerPrompt master (prompt, answer) =
  let received = Buffer.create (String.length prompt) in
  await 15
    ("prompt " ^ String.escaped prompt)
    (fun () ->
      Buffer.add_string received (drain master);
      let actual = Buffer.contents received in
      require
        (String.starts_with ~prefix:actual prompt)
        (Printf.sprintf "Expected prompt %S, got %S" prompt actual);
      if actual = prompt then Some () else None);
  let length = String.length answer in
  require
    (Unix.write_substring master answer 0 length = length)
    "Short prompt reply"

type promptSession =
  | Interactive of (string * string) list
  | RedirectInput
  | RedirectError
  | CI

let runPrompt name session expected =
  withPty ~setup:setupPrompt (fun master slave ->
      withFile "redirected" (fun file ->
          let stdin, stderr, ci, exchanges =
            match session with
            | Interactive exchanges -> (slave, slave, "0", exchanges)
            | RedirectInput -> (file, slave, "0", [])
            | RedirectError -> (slave, file, "0", [])
            | CI -> (slave, slave, " true ", [])
          in
          let env = [| "TERM=xterm"; "CI=" ^ ci |] in
          let status =
            withFile "report" (fun out ->
                launch ~env name stdin out stderr (fun _ ->
                    List.iter (answerPrompt master) exchanges))
          in
          let output = read "report"
          and extra = drain master ^ read "redirected" in
          require
            (status = Unix.WEXITED 0 && extra = "")
            (Printf.sprintf "%s failed or left unexpected stderr %S" name extra);
          require
            (output = expected ^ "\n")
            (Printf.sprintf "%s: expected %S, got %S" name (expected ^ "\n")
               output)))

let prompts () =
  (* Isolate each reason canAsk can be false. The E2E cases already cover
     fully redirected descriptors and confirm delegates to ask. *)
  runPrompt "ask" RedirectInput "none";
  runPrompt "ask" RedirectError "none";
  runPrompt "ask" CI "none";
  runPrompt "select" CI "none";
  let once name prompt input =
    runPrompt name (Interactive [ (prompt, input) ])
  in
  let ask = once "ask" "Name? " in
  ask "Zoë\n" "some:Zoë";
  ask "\n" "some:";
  ask "\004" "none";
  ask "\xff\n" "none";
  let confirm = once "confirm" "Continue? [y/N] " in
  confirm "  YeS  \n" "true";
  confirm "yep\n" "false";
  confirm "\004" "false";
  let menu =
    "Pick\n  \027[1m1\027[0m. alpha\n  \027[1m2\027[0m. beta\nEnter number: "
  in
  runPrompt "select"
    (Interactive
       [
         (menu, "wat\n");
         ("\027[31mPlease enter a number\027[0m\n" ^ menu, "3\n");
         ("\027[31mInvalid selection\027[0m\n" ^ menu, " +2 \n");
       ])
    "some:beta";
  once "select" menu "\004" "none";
  once "select" menu "\xff\n" "none"

type stimulus = Send of string list | Signal of int | Resize | NoInput

let terminal name stimulus =
  withPty (fun master slave ->
      let drive pid =
        if stimulus <> NoInput then
          await 15 (name ^ " entering raw mode") (fun () ->
              if (Unix.tcgetattr slave).Unix.c_icanon then None else Some ());
        match stimulus with
        | NoInput -> ()
        | Resize -> resize pid
        | Signal signum -> Unix.kill pid signum
        | Send chunks ->
            List.iteri
              (fun i text ->
                if i > 0 then Unix.sleepf 0.08;
                let n = String.length text in
                require
                  (Unix.write_substring master text 0 n = n)
                  "Short terminal write")
              chunks
      in
      let status =
        withFile "report" (fun err -> launch name slave slave err drive)
      in
      (status, drain master, read "report"))

let input () =
  let check name stimulus expected =
    let status, echo, report = terminal name stimulus in
    require
      (status = Unix.WEXITED 0 && report = expected)
      (Printf.sprintf "%s expected %S, got %S" name expected report);
    if name = "secret" then require (echo = "\r\n") "Secret input was echoed"
  in
  List.iter
    (fun (text, expected) -> check "key" (Send [ text ]) expected)
    [
      ("a", "A|a|1");
      ("!", "SHIFT+D1|!|1");
      ("\000", "CTRL+Spacebar||1");
      ("\003", "CTRL+C||1");
      ("\027X", "ALT+SHIFT+X|X|1");
      ("\027\003", "ALT+CTRL+C||1");
      ("\027", "Escape||1");
      ("\027[A", "UpArrow||1");
      ("\027[1;6D", "CTRL+SHIFT+LeftArrow||1");
      ("\027[15~", "F5||1");
      ("二😀\n", "Packet|二😀\n|1");
      ("\r\r", "Enter|\n\n|1");
    ];
  check "keys" (Send [ "\027[B\027[B\r" ]) "DownArrow:2|Enter:1";
  check "key" Resize "NoName||1";
  check "input" (Send [ "\027[<0;3;4M"; "a" ]) "1B5B3C303B333B344D|61|";
  check "raw" (Send [ "\003"; "xy" ]) "+03|+78|79|-";
  check "rawresize" Resize "E4";
  check "secret" (Send [ "sëcret\nignored" ]) "sëcret";
  check "secret" (Send [ "二"; "😀"; "\127"; "a"; "\r" ]) "二a";
  List.iter
    (fun signum ->
      require
        (terminal "held" (Signal signum) = (Unix.WSIGNALED signum, "<bye>", ""))
        "Terminal signal cleanup")
    [ Sys.sigterm; Sys.sigint ];
  require
    (terminal "heldexit" NoInput = (Unix.WEXITED 0, "<bye>", ""))
    "Normal terminal cleanup";
  let status, echo, report = terminal "heldcrash" NoInput in
  require
    (status = Unix.WEXITED 1 && echo = "<bye>" && report <> "")
    "Terminal cleanup after crash"

(* Closed stdin takes the error path, unlike EOF on a redirected stream. *)
let closedInput () =
  withFile "report" (fun fd ->
      match Unix.fork () with
      | 0 -> (
          try
            Unix.dup2 fd Unix.stderr;
            Unix.close Unix.stdin;
            Unix.execv "./all" [| "./all" |]
          with _ -> Unix._exit 127)
      | pid ->
          let status =
            Fun.protect ~finally:(fun () -> stop pid) (fun () -> wait pid)
          in
          let error = read "report" in
          require
            (status <> Unix.WEXITED 0 && contains error "errno 9")
            ("Closed stdin: " ^ error))

let streams () =
  closedInput ();
  List.iter
    (fun (payload, expected) ->
      write "input.bin" payload;
      let fd = Unix.openfile "input.bin" [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
      let status =
        Fun.protect
          ~finally:(fun () -> Unix.close fd)
          (fun () ->
            withFile "output.bin" (fun out -> launch "all" fd out out ignore))
      in
      require
        (status = Unix.WEXITED 0 && read "output.bin" = expected)
        "Raw stdout after stdin decoding")
    [
      ("\xffa\xe0\x80\x80", "�a���");
      (String.make 200000 'x', String.make 200000 'x');
    ];
  List.iter
    (fun name ->
      let _, err = run ~code:1 ("./" ^ name) [] in
      require (contains err "out-of-range" && not (contains err "leaks:")) err)
    [ "invalid"; "overflow" ]

let test compiler =
  prepare compiler;
  identity ();
  streams ();
  descriptors ();
  prompts ();
  input ()
