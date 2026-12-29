(* Compare peak resident memory for the same executable at 1x and 4x load.
   Keep the server running across requests to catch per-connection growth. *)
[@@@warning "-4-42"]

open Support

external peakKiB : int -> int option = "dark_test_peak_kib"

let measure path rounds expected =
  let fd =
    Unix.openfile "output" [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
  in
  let pid =
    Fun.protect
      ~finally:(fun () -> Unix.close fd)
      (fun () ->
        Unix.create_process path
          [| path; string_of_int rounds |]
          Unix.stdin fd fd)
  in
  let peak =
    Fun.protect
      ~finally:(fun () -> stop pid)
      (fun () -> await 300 path (fun () -> peakKiB pid))
  in
  let out = read "output" in
  require (out = string_of_int (expected rounds) ^ "\n") (path ^ ": " ^ out);
  peak

let flat name allowance before after =
  require
    (after <= before + allowance)
    (Printf.sprintf "%s grew from %d to %d KiB" name before after)

let workloads =
  let row i = Printf.sprintf "%d,row %d,x" (i + 1) (i + 1) in
  let length = String.length (String.concat "\n" (List.init 4000 row)) in
  let shrink =
    {|let row (i: Int64) : String = Stdlib.Int64.toString(i) + ",row " + Stdlib.Int64.toString(i) + ",x"
let rows (n: Int64) (acc: List<String>) : List<String> =
  if n == 0s64 then acc else rows(n - 1s64, Stdlib.List.prepend(acc, row(n)))
let shrink (text: String) : Int64 =
  Stdlib.String.byteLength(Stdlib.List.fold(Stdlib.List.range(1s64, 1000s64), text, fun acc _ ->
    Stdlib.String.byteSlice(acc, 17s64, Stdlib.String.byteLength(acc))))
let text = Stdlib.String.join(rows(4000s64, []), "\n") in
let rounds = match Stdlib.Cli.__Args.int64(0s64) with | Ok(n) -> n | Error(message) -> Builtin.crash(message) in
Stdlib.List.fold(Stdlib.List.range(1s64, rounds), 0s64, fun total _ -> total + shrink(text))
|}
  in
  let blobs =
    {|let filler (piece: String) (n: Int64) : String =
  Stdlib.String.join(Stdlib.List.map(Stdlib.List.range(1s64, n), fun _ -> piece), "")
let size (i: Int64) : Int64 = 5000s64 + (i * 7919s64) % 60000s64
let rounds = match Stdlib.Cli.__Args.int64(0s64) with | Ok(n) -> n | Error(message) -> Builtin.crash(message) in
Stdlib.List.fold(Stdlib.List.range(1s64, rounds * 100s64), 0s64, fun total i ->
  let text = filler("xy", size(i)) in
  total + Stdlib.Bytes.length(Stdlib.Blob.fromString(text + "z")))
|}
  in
  let blobLength n =
    List.init (n * 100) (fun i -> (2 * (5000 + ((i + 1) * 7919 mod 60000))) + 1)
    |> List.fold_left ( + ) 0
  in
  let closures =
    {|let filler (piece: String) (n: Int64) : String =
  Stdlib.String.join(Stdlib.List.map(Stdlib.List.range(1s64, n), fun _ -> piece), "")
let round (r: Int64) : Int64 =
  let big = filler("q", 10000s64 + r * 13s64) in
  let d = Stdlib.List.fold(Stdlib.List.range(1s64, 2000s64), Stdlib.Dict.empty, fun acc i ->
    Stdlib.Dict.set(acc, Stdlib.Int64.toString(i), filler("v", i % 300s64))) in
  let xs = Stdlib.List.map(Stdlib.List.range(1s64, 20000s64), fun x -> Stdlib.String.byteLength(big) + x) in
  Stdlib.Dict.size(d) + Stdlib.List.length(Stdlib.List.filter(xs, fun x -> x % 2s64 == 0s64))
let rounds = match Stdlib.Cli.__Args.int64(0s64) with | Ok(n) -> n | Error(message) -> Builtin.crash(message) in
Stdlib.List.fold(Stdlib.List.range(1s64, rounds * 4s64), 0s64, fun total r -> total + round(r))
|}
  in
  [
    ("shrink", shrink, fun n -> n * (length - (1000 * 17)));
    ("blobs", blobs, blobLength);
    ("closures", closures, fun n -> n * 4 * 12000);
  ]

let rss pid =
  let path = Printf.sprintf "/proc/%d/status" pid in
  match List.find_opt (String.starts_with ~prefix:"VmRSS:") (lines path) with
  | Some line -> Scanf.sscanf line "VmRSS: %d kB" Fun.id
  | None -> failwith ("Missing VmRSS in " ^ path)

let ask address requests body =
  let request =
    Printf.sprintf "POST /n HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\n\r\n%s"
      (String.length body) body
  in
  let rec headers ic length =
    match input_line ic |> String.trim |> String.lowercase_ascii with
    | "" -> (
        match length with Some n -> n | None -> failwith "No content length")
    | line when String.starts_with ~prefix:"content-length:" line ->
        headers ic (Some (Scanf.sscanf line "content-length: %d" Fun.id))
    | _ -> headers ic length
  in
  let rec send n =
    if n > 0 then (
      let ic, oc = Unix.open_connection address in
      let fd = Unix.descr_of_in_channel ic in
      List.iter
        (fun option -> Unix.setsockopt_float fd option 30.)
        [ Unix.SO_RCVTIMEO; Unix.SO_SNDTIMEO ];
      Fun.protect
        ~finally:(fun () ->
          close_out_noerr oc;
          close_in_noerr ic)
        (fun () ->
          for _ = 1 to min 90 n do
            output_string oc request;
            flush oc;
            let response = really_input_string ic (headers ic None) in
            require
              (response = string_of_int (String.length body))
              ("HTTP response: " ^ response)
          done);
      send (n - 90))
  in
  send requests

let serverSource =
  {|
let handler (req: Stdlib.Http.Request) : Stdlib.Http.Response =
  Stdlib.Http.responseWithText(200s64, Stdlib.Int64.toString(Stdlib.Bytes.length(req.body)))

match Stdlib.Cli.__Args.int64(0s64) with
| Ok(port) ->
    let config = Stdlib.HttpServer.Config.Config {
        address = "127.0.0.1", port = Stdlib.Net.Port { __port = port }, maxBodyBytes = 4194304s64, requestTimeoutMs = None, middleware = [] } in
    (match Stdlib.HttpServer.serve(config, handler, fun _ -> Stdlib.printLine("LISTENING")) with
     | Ok(()) -> Stdlib.printLine("STOPPED")
     | Error(message) -> Stdlib.printLine(message))
| _ -> Stdlib.printLine("usage: server PORT")
|}

let server () =
  let path = "./server" in
  let probe = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.bind probe (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let address = Unix.getsockname probe in
  Unix.close probe;
  let port =
    match address with
    | Unix.ADDR_INET (_, port) -> port
    | _ -> failwith "Expected TCP socket"
  in
  let rd, wr = Unix.pipe ~cloexec:true () in
  let pid =
    Unix.create_process path
      [| path; string_of_int port |]
      Unix.stdin wr Unix.stderr
  in
  Unix.close wr;
  let ic = Unix.in_channel_of_descr rd in
  Fun.protect
    ~finally:(fun () ->
      stop pid;
      close_in_noerr ic)
    (fun () ->
      let ready, _, _ = Unix.select [ rd ] [] [] 30. in
      require
        (ready <> [] && input_line ic = "LISTENING")
        "HTTP server did not start";
      ask address 500 "";
      let before = rss pid in
      ask address 5000 "";
      let after = rss pid in
      flat "HTTP keep-alive" 2048 before after;
      ask address 3 (String.make (1 lsl 20) 'x');
      flat "1 MiB bodies" (16 * 1024) after (rss pid);
      Unix.kill pid Sys.sigint;
      ignore (wait pid))

let test compiler =
  let programs =
    List.map (fun (name, source, _) -> Expression (name, source)) workloads
  in
  let measureServer = Sys.file_exists "/proc/self/status" in
  let programs =
    if measureServer then Source ("server", serverSource) :: programs
    else programs
  in
  ignore (batch compiler [ "--allow-internal" ] programs);
  List.iter
    (fun (name, _, expected) ->
      let path = "./" ^ name in
      let before = measure path 5 expected in
      flat name (16 * 1024) before (measure path 20 expected))
    workloads;
  if measureServer then server ()
