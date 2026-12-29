(* Exercise differential replay and minimization with a deterministic oracle. *)
open Support

let test tester () =
  let oracle answer =
    write "oracle" ("#!/bin/sh\necho " ^ answer ^ "\n");
    Unix.chmod "oracle" 0o700
  in
  let invoke ?(interpreter = "./oracle") ?code args =
    run ~timeout:900 ?code tester
      ([ "--interpreter"; interpreter; "--artifacts"; "artifacts" ]
      @ cache @ args)
  in
  let replay = [ "--replay"; "input.dark" ] in
  oracle "true";
  write "input.dark" {|let value = "hé🚀" in value == "hé🚀"|};
  ignore (invoke replay);
  oracle "0";
  let minimize source =
    write "input.dark" source;
    let out, _ = invoke [ "--minimize"; "input.dark" ] in
    let reduced = read "input.min.dark" in
    require
      (String.length reduced < String.length source)
      ("Failed to reduce " ^ source);
    (out, reduced)
  in
  ignore (minimize {|let unused = "hé🚀" in if true then 4s64 + 1s64 else 99s64|});
  let _, err = invoke ~code:1 [ "--replay"; "input.min.dark" ] in
  require (contains err "result mismatch") err;
  let out, reduced =
    minimize
      "let bad (input: Int64) : Bool = input\nif true then 4s64 + 1s64 else 99s64\n"
  in
  require
    (contains reduced "let bad" && contains out "compiler rejected")
    (out ^ reduced);
  oracle "unsupported";
  write "input.dark" "42s64\n";
  let _, err = invoke ~code:1 replay in
  require (contains err "interpreter rejected") err;
  let _, err = invoke ~interpreter:"./missing" ~code:2 replay in
  require (contains err "not on PATH") err;
  oracle "0";
  ignore (invoke ~code:1 [ "--seed"; "1234"; "--depth"; "1"; "--limit"; "10" ]);
  match
    Sys.readdir "artifacts" |> Array.to_list
    |> List.filter (fun file ->
        String.starts_with ~prefix:"seed-" file
        && Filename.check_suffix file ".dark")
  with
  | [ file ] ->
      require
        (Sys.file_exists ("artifacts/" ^ Filename.remove_extension file ^ ".txt")
        && Sys.file_exists "artifacts/current.dark")
        "Missing differential finding"
  | _ -> failwith "Expected one saved differential finding"

let () =
  match Array.to_list Sys.argv with
  | [ _; tester ] -> temporary (test (Unix.realpath tester))
  | _ -> failwith "Expected differential testing tool"
