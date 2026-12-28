(* One local, short-lived HTTP peer. Run the server in a separate process
   so the client and the TLS peer have independent Lwt schedulers. *)
open Lwt.Syntax

let response ?(status = "200 OK") ?(headers = "") body =
  Printf.sprintf
    "HTTP/1.1 %s\r\nConnection: close\r\n%sContent-Length: %d\r\n\r\n%s" status
    headers (String.length body) body

let serve listener tls answer =
  Unix.set_nonblock listener;
  let listener = Lwt_unix.of_unix_file_descr ~blocking:false listener in
  let rec headers ic =
    let* line = Lwt_io.read_line ic in
    if line = "" then Lwt.return_unit else headers ic
  in
  let accept () =
    match tls with
    | None ->
        let* fd, _ = Lwt_unix.accept listener in
        let close () = Lwt_unix.close fd in
        Lwt.return
          ( Lwt_io.of_fd ~mode:Lwt_io.input ~close:(fun () -> Lwt.return_unit) fd,
            Lwt_io.of_fd ~mode:Lwt_io.output ~close fd )
    | Some cert -> (
        let* result = Tls_lwt.accept cert listener in
        match result with
        | Error (`Msg msg) -> failwith msg
        | Ok (channels, _) -> Lwt.return channels)
  in
  let handle () =
    let* ic, oc = accept () in
    Lwt.finalize
      (fun () ->
        let* request = Lwt_io.read_line ic in
        let* () = headers ic in
        match String.split_on_char ' ' request with
        | [ "GET"; path; _ ] ->
            let* () = Lwt_io.write oc (answer path) in
            Lwt_io.flush oc
        | _ -> failwith ("Unexpected HTTP request " ^ request))
      (fun () ->
        let* () = Lwt_io.close oc in
        Lwt_io.close ic)
  in
  let rec loop () =
    let* () =
      Lwt.catch handle (function
        (* The untrusted client rejects the certificate during the handshake.
           tls-lwt can surface its alert as a server-side protocol failure. *)
        | Tls_lwt.Tls_failure _ | Tls_lwt.Tls_alert _ | End_of_file ->
            Lwt.return_unit
        | exn -> Lwt.fail exn)
    in
    loop ()
  in
  Lwt_main.run (loop ())

let withServer ?tls answer action =
  let fd = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.bind fd (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  Unix.listen fd 16;
  let port =
    match Unix.getsockname fd with
    | Unix.ADDR_INET (_, port) -> port
    | Unix.ADDR_UNIX _ -> failwith "Expected loopback socket"
  in
  match Lwt_unix.fork () with
  | 0 -> (
      try serve fd tls answer
      with exn ->
        prerr_endline (Printexc.to_string exn);
        Unix._exit 1)
  | pid ->
      Unix.close fd;
      let scheme =
        if Option.is_some tls then "https://localhost:" else "http://127.0.0.1:"
      in
      Fun.protect
        ~finally:(fun () ->
          Unix.kill pid Sys.sigkill;
          let _, status = Unix.waitpid [] pid in
          Support.require
            (status = Unix.WSIGNALED Sys.sigkill)
            "Local HTTP peer stopped unexpectedly")
        (fun () -> action (scheme ^ string_of_int port))
