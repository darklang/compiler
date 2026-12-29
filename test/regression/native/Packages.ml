(* Server-side observations, mutable inventories and CLI reports. Static
   language behavior lives in the hosted E2E cases using the same entities. *)
[@@@warning "-4-42"]

open Support
module F = PackageFixtures
module J = Yojson.Safe
module S = Set.Make (String)

let requested () = lines "requests"
let clear () = write "requests" ""

let serve paths action =
  clear ();
  Peer.withServer
    (fun path ->
      Out_channel.with_open_gen [ Open_append; Open_text ] 0o600 "requests"
        (fun oc -> output_string oc (path ^ "\n"));
      match F.M.find_opt path paths with
      | Some (Some json) -> Peer.response json
      | Some None | None -> Peer.response ~status:"404 Not Found" "null")
    action

(* A browse of Big would expose 120 unrelated descendants. A lookup confined
   to Big.App.Math should never touch any of those locations, even on a miss. *)
let tree paths =
  let listing children =
    Some
      (J.to_string
         (`Assoc
            [
              ( "submodules",
                `List
                  (List.map
                     (fun parts -> `List (List.map (fun s -> `String s) parts))
                     children) );
              ("types", `List []);
              ("fns", `List []);
              ("values", `List []);
              ("traits", `List []);
              ("impls", `List []);
              ("tests", `List []);
            ]))
  in
  let unrelated = List.init 20 (fun i -> "Unrelated" ^ string_of_int i) in
  let paths =
    F.M.add "/Big"
      (listing
         ([ "Big"; "App" ] :: List.map (fun name -> [ "Big"; name ]) unrelated))
      paths
  in
  let paths = F.M.add "/Big.App" (listing [ [ "Big"; "App"; "Math" ] ]) paths in
  List.fold_left
    (fun paths name ->
      F.M.add ("/Big." ^ name)
        (listing
           (List.init 5 (fun j -> [ "Big"; name; "Part" ^ string_of_int j ])))
        paths)
    paths unrelated

let reads compiler paths =
  serve (tree paths) (fun server ->
      let invoke ?code args =
        dark ?code compiler ([ "--package-server"; server ] @ args)
      in
      let twice () =
        clear ();
        write "reads" "";
        ignore
          (invoke
             [
               "-q";
               "--reads";
               "reads";
               "-e";
               "Big.App.Math.twice(41s64)";
               "-o";
               "twice";
             ]);
        require (stdoutOf "./twice" [] = "42\n") "Hosted dependency";
        (S.of_list (lines "reads"), S.of_list (requested ()))
      in
      let first, cold = twice () in
      let second, warm = twice () in
      let byHash = S.filter (fun path -> contains path "helper-hash") cold in
      require
        (S.equal byHash (S.singleton "/function/get/with-location/helper-hash"))
        "Unexpected hash-only reads";
      require
        (S.equal cold first && S.equal first second && S.subset warm cold
        && not (S.equal warm cold))
        ("--reads must include cached answers: " ^ read "reads");
      let out, err =
        invoke ~code:1 [ "-q"; "-e"; "Big.App.Math.nope(41s64)"; "-o"; "nope" ]
      in
      require (contains (out ^ err) "Big.App.Math.nope") (out ^ err);
      require
        (not
           (S.exists
              (fun path -> contains path "Unrelated")
              (S.union cold (S.of_list (requested ())))))
        "Browsed unrelated modules";
      clear ();
      let out, _ =
        invoke [ "--check"; "Big.App.Math.inc"; "Big.App.Math.inc" ]
      in
      require
        (out = "Big.App.Math.inc: compiles\nBig.App.Math.inc: compiles\n")
        out;
      let paths = requested () in
      require
        (paths <> [] && List.length paths = S.cardinal (S.of_list paths))
        ("Duplicate reads: " ^ read "requests"))

let reports compiler paths =
  serve paths (fun server ->
      let args = [ "--package-server"; server ] in
      let failure =
        "uses the match pattern MPFuture, which this compiler does not support"
      in
      let names =
        [
          "Hosted.pipePlus";
          "Hosted.price";
          "Hosted.unknownPattern";
          "Hosted.__helper";
          "Hosted.bytesLen";
          "Hosted.conversions";
          "Hosted.recordKey";
        ]
      in
      let out, _ = dark ~code:1 compiler (args @ ("--check" :: names)) in
      let expected =
        List.map
          (fun name ->
            name ^ ": "
            ^
            if name = "Hosted.unknownPattern" then "can't compile: " ^ failure
            else "compiles")
          names
      in
      require (out = String.concat "\n" expected ^ "\n") out;
      let item name text =
        write (name ^ ".dark") text;
        `Assoc
          [
            ("kind", `String "expression");
            ("name", `String name);
            ("source", `String (name ^ ".dark"));
            ("output", `String name);
          ]
      in
      J.to_file "manifest.json"
        (`List
           [
             item "bad" "Hosted.unknownPattern(1s64)";
             item "missing" {|Stdlib.Dict.noSuchFunction(Dict { a: 1s64 }, "a")|};
             item "good" "Hosted.pipePlus(2s64)";
           ]);
      let _, err =
        dark ~code:1 compiler
          ([
             "--batch";
             "-q";
             "--keep-going";
             "--report";
             "report.jsonl";
             "--manifest";
             "manifest.json";
           ]
          @ args)
      in
      require (contains err "expression bad") err;
      let reasons =
        lines "report.jsonl"
        |> List.map (fun line ->
            J.Util.(J.from_string line |> member "reason" |> to_string))
      in
      require
        (reasons
        = [
            failure;
            "uses function or value Stdlib.Dict.noSuchFunction, which the \
             compiler does not define";
            "";
          ])
        (read "report.jsonl");
      require
        (stdoutOf "./good" [] = "3\n")
        "Batch failed to continue after a bad expression")

let traits compiler rows =
  let expression = "Hosted.ToText.toText(42s64)" in
  let compile ?code server source =
    dark ?code compiler
      [ "-q"; "--package-server"; server; "-e"; source; "-o"; "describe" ]
  in
  let inventory rows =
    let paths = F.responses rows in
    (* A nominal leaf shadows the implementation's parent module. *)
    F.M.add "/Hosted.Int64" (Some {|{"hash":{"Hash":["shadowed-type"]}}|}) paths
  in
  let full = inventory rows in
  let rival =
    List.filter_map
      (function
        | `List [ `String "impl"; `String "Hosted.Int64.ToText"; `Assoc fields ]
          ->
            let hash = `Assoc [ ("Hash", `List [ `String "rival-hash" ]) ] in
            Some
              (`List
                 [
                   `String "impl";
                   `String "Hosted.Rival";
                   `Assoc (("hash", hash) :: List.remove_assoc "hash" fields);
                 ])
        | _ -> None)
      rows
  in
  let absent =
    List.filter
      (function
        | `List [ _; `String "Hosted.Int64.ToText"; _ ] -> false | _ -> true)
      rows
  in
  let check server =
    ignore (compile server expression);
    require (stdoutOf "./describe" [] = "hosted\n") "Hosted implementation"
  in
  serve full (fun server ->
      ignore
        (compile server {|Hosted.describe(42s64) + Hosted.stdlibDescribe(42s64)|});
      require
        (List.mem "/Hosted.Int64" (requested ())
        && not (contains (read "requests") "stdlib-trait-hash"))
        (read "requests"));
  serve
    (inventory (rival @ rows))
    (fun server ->
      let out, err = compile ~code:1 server expression in
      require (contains (out ^ err) "Ambiguous implementation") (out ^ err));
  serve (inventory absent) (fun server ->
      let out, err = compile ~code:1 server expression in
      require (contains (out ^ err) "No implementation of trait") (out ^ err));
  let offline =
    serve full (fun server ->
        check server;
        server)
  in
  check offline

let savedTraitCalls compiler rows ~expression ~hashes =
  let compile server =
    ignore
      (dark compiler
         [
           "-q";
           "--package-server";
           server;
           "-e";
           expression;
           "-o";
           "saved-targets";
         ]);
    require (stdoutOf "./saved-targets" [] = "old|current\n")
      "Saved trait methods changed with the active package revision"
  in
  let offline =
    serve (F.responses rows) (fun server ->
        compile server;
        List.iter
          (fun hash ->
            require
              (List.mem ("/function/get/with-location/" ^ hash) (requested ()))
              ("Saved trait method was not fetched by hash: " ^ hash))
          hashes;
        server)
  in
  compile offline

let test compiler directory =
  let rows = F.rows directory in
  reads compiler (F.responses (rows "browse"));
  reports compiler (F.responses (rows "syntax"));
  traits compiler (rows "traits");
  savedTraitCalls compiler
    (rows "saved-trait-targets")
    ~expression:{|SavedTrait.old(1) + "|" + SavedTrait.current(1)|}
    ~hashes:[ "saved-method-v1"; "saved-method-v2" ];
  savedTraitCalls compiler
    (rows "saved-trait-bounds")
    ~expression:{|SavedGeneric.old(1) + "|" + SavedGeneric.current(1)|}
    ~hashes:[ "generic-method-v1"; "generic-method-v2" ];
  serve
    (F.responses (rows "embedded"))
    (fun server ->
      let out, _ =
        dark compiler
          [ "--package-server"; server; "--check"; "Darklang.Stdlib.incXor" ]
      in
      require
        (contains out "incXor: compiles"
        && List.mem "/Darklang.Stdlib.Int64" (requested ())
        && not (contains (read "requests") "xor-method-hash"))
        (out ^ read "requests"))
