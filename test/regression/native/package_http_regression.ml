(* package_http_regression.ml - HTTP redirects, chunking and TLS authentication. *)
open Dark_compiler

let require condition message = if not condition then failwith message

let certificate () =
  let privateKey = X509.Private_key.generate ~bits:2048 `RSA in
  let subject =
    X509.Distinguished_name.
      [ Relative_distinguished_name.singleton (CN (Common_name.v "localhost")) ]
  in
  let request =
    match X509.Signing_request.create subject privateKey with
    | Ok request -> request
    | Error (`Msg message) -> failwith message
  in
  let time seconds =
    match Ptime.of_float_s seconds with
    | Some time -> time
    | None -> failwith "Invalid certificate test time"
  in
  let now = Unix.gettimeofday () in
  let names =
    X509.General_name.add X509.General_name.DNS [ "localhost" ]
      X509.General_name.empty
  in
  let extensions =
    X509.Extension.(
      empty
      |> add Basic_constraints (true, (true, None))
      |> add Key_usage
           (true, [ `Digital_signature; `Key_encipherment; `Key_cert_sign ])
      |> add Subject_alt_name (false, names))
  in
  let certificate =
    match
      X509.Signing_request.sign request
        ~valid_from:(time (now -. 3600.))
        ~valid_until:(time (now +. 86400.))
        ~extensions privateKey subject
    with
    | Ok certificate -> certificate
    | Error error ->
        failwith (Format.asprintf "%a" X509.Validation.pp_signature_error error)
  in
  Support.write "cert.pem" (X509.Certificate.encode_pem certificate);
  `Single ([ certificate ], privateKey)

let answer = function
  | "/redirect" ->
      Peer.response ~status:"302 Found" ~headers:"Location: /text\r\n" ""
  | "/text" ->
      Peer.response ~headers:"Content-Type: text/plain; charset=utf-16le\r\n"
        "\xff\xfeA\x00\x3d\xd8\x00\xde"
  | "/missing" -> Peer.response ~status:"404 Not Found" "missing"
  | "/secure" ->
      (* Delimit the body by EOF so the client waits for the server's TLS
         close_notify instead of disconnecting as soon as it reads six bytes. *)
      "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nsecure"
  | "/chunked" ->
      "HTTP/1.1 200 OK\r\n\
       Connection: close\r\n\
       Transfer-Encoding: chunked\r\n\
       \r\n"
      ^ String.concat ""
          (List.init 10 (fun _ -> "2710\r\n" ^ String.make 10000 'x' ^ "\r\n"))
      ^ "0\r\n\r\n"
  | path -> failwith ("Unexpected path " ^ path)

let test executable () =
  let tls = certificate () in
  Peer.withServer answer (fun http ->
      Peer.withServer ~tls answer (fun https ->
          List.iter
            (fun (mode, env) ->
              ignore
                (Support.run ~timeout:60 "env"
                   ([ "-i" ] @ env
                   @ [ executable; http; https ^ "/secure"; mode ])))
            [
              ("trusted", [ "SSL_CERT_FILE=" ^ Unix.realpath "cert.pem" ]);
              ("untrusted", []);
            ]))

let () =
  match Array.to_list Sys.argv with
  | [ executable ] -> Support.temporary (test (Unix.realpath executable))
  | [ _; http; https; mode ] ->
      let client = PackageIO.create () in
      Fun.protect
        ~finally:(fun () -> PackageIO.dispose client)
        (fun () ->
          require
            (PackageIO.get client (http ^ "/redirect") = (200, "A😀"))
            "Redirect or UTF-16 response decoding";
          require
            (PackageIO.get client (http ^ "/missing") = (404, "missing"))
            "HTTP status preservation";
          require
            (PackageIO.get client (http ^ "/chunked")
            = (200, String.make 100000 'x'))
            "Chunked response body";
          if mode = "trusted" then
            require
              (PackageIO.get client https = (200, "secure"))
              "Verified TLS response"
          else
            let rejected =
              try
                ignore (PackageIO.get client https);
                false
              with Tls_lwt.Tls_failure (`Error (`AuthenticationFailure _)) ->
                true
            in
            require rejected "Untrusted TLS certificate accepted");
      PackageIO.dispose client;
      let rejected =
        try
          ignore (PackageIO.get client http);
          false
        with Invalid_argument _ -> true
      in
      require rejected "Disposed HTTP client accepted a request";
      print_endline ("OCaml HTTP/TLS regressions passed (" ^ mode ^ ")")
  | _ -> failwith "Expected HTTP URL, HTTPS URL and TLS mode"
