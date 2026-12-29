(* Interpreter JSON for offline E2E cases and live package-server integration tests.
   Each line supplies an entity kind, qualified location and ProgramTypes body.
   Alias rows bind a second name to an existing content hash. *)
[@@@warning "-4-42"]

open Dark_compiler
module J = Yojson.Safe
module M = Map.Make (String)

let hash id = `Assoc [ ("Hash", `List [ `String id ]) ]
let parts name = String.split_on_char '.' name
let strings xs = `List (List.map (fun x -> `String x) xs)

let location name =
  match parts name with
  | owner :: rest -> (
      match List.rev rest with
      | leaf :: modules ->
          `Assoc
            [
              ("owner", `String owner);
              ("modules", strings (List.rev modules));
              ("name", `String leaf);
            ]
      | [] -> Crash.crash ("Unqualified package item " ^ name))
  | [] -> Crash.crash "Empty package location"

(* Generate the deep trees here to keep the fixtures reviewable. The addition
   chain exceeds the old JSON depth bound. The conditional mimics __fromErrno. *)
let deepFunctions () =
  let json = J.from_string in
  let arg = json {|{"EArg":[2,0]}|} in
  let int i = `Assoc [ ("EInt64", `List [ `Int 3; `Int i ]) ] in
  let increment =
    json
      {|{"EFnName":[1,{"originalName":["Hosted","pipePlus"],"resolved":{"Ok":[{"name":{"Package":[{"Hash":["pipe-hash"]}]},"location":{"owner":"Hosted","modules":[],"name":"pipePlus"}}]}},[]]}|}
  in
  let nested =
    List.fold_left
      (fun body _ ->
        `Assoc
          [ ("EApply", `List [ `Int 2; increment; `List []; `List [ body ] ]) ])
      arg (List.init 180 Fun.id)
  in
  let chain =
    List.fold_right
      (fun i body ->
        let test =
          `Assoc
            [
              ( "EInfix",
                `List
                  [
                    `Int 1;
                    json {|{"InfixFnCall":[{"ComparisonEquals":[]}]}|};
                    arg;
                    int i;
                    json {|{"Unknown":[]}|};
                  ] );
            ]
        in
        `Assoc [ ("EIf", `List [ `Int 2; test; int (10 * i); body ]) ])
      (List.init 150 Fun.id) (int (-1))
  in
  let fn name body =
    `List
      [
        `String "function";
        `String ("Hosted." ^ name);
        `Assoc
          [
            ("hash", hash name);
            ("typeParams", `List []);
            ("bounds", `List []);
            ("parameters", json {|[{"name":"x","typ":{"TInt64":[]}}]|});
            ("returnType", json {|{"TInt64":[]}|});
            ("body", body);
          ];
      ]
  in
  [ fn "deepAdds" nested; fn "elseIfChain" chain ]

let rec rows directory fixture =
  let file = Filename.concat directory (fixture ^ ".jsonl") in
  let data =
    In_channel.with_open_text file In_channel.input_lines
    |> List.map (fun line -> J.from_string line)
  in
  if fixture = "syntax" then deepFunctions () @ data
  else if String.starts_with ~prefix:"traits-" fixture then
    data @ rows directory "traits"
  else data

let responses rows =
  let paths = ref M.empty and listings = ref M.empty in
  let put path json = paths := M.add path (Some (J.to_string json)) !paths in
  let rec names name =
    List.iter
      (fun k ->
        let path = "/" ^ k ^ "/find/" ^ name in
        if not (M.mem path !paths) then paths := M.add path None !paths)
      [ "function"; "value"; "type"; "trait"; "impl" ];
    match String.rindex_opt name '.' with
    | Some i -> names (String.sub name 0 i)
    | None -> ()
  in
  let find kind name id =
    names name;
    put ("/" ^ kind ^ "/find/" ^ name) (hash id)
  in
  let rec listItem name field item =
    match String.rindex_opt name '.' with
    | None -> ()
    | Some i ->
        let parent = String.sub name 0 i in
        let entries = Option.value ~default:[] (M.find_opt parent !listings) in
        if not (List.mem (field, item) entries) then (
          listings := M.add parent ((field, item) :: entries) !listings;
          listItem parent "submodules" (strings (parts parent)))
  in
  List.iter
    (function
      | `List [ `String "alias"; `String kind; `String name; `String id ] ->
          find kind name id
      | `List [ `String kind; `String name; body ] -> (
          let id =
            match J.Util.(body |> member "hash" |> member "Hash") with
            | `List [ `String id ] -> id
            | _ -> Crash.crash ("Missing fixture hash for " ^ name)
          in
          let located =
            `Assoc [ ("entity", body); ("location", location name) ]
          in
          names name;
          match kind with
          | "trait" ->
              listItem name "traits" located;
              (* An empty method listing makes the browser continue at the enclosing trait module. *)
              if not (M.mem name !listings) then
                listings := M.add name [] !listings;
              List.iter
                (fun method_ ->
                  names
                    (name ^ "." ^ J.Util.(method_ |> member "name" |> to_string)))
                J.Util.(body |> member "methods" |> to_list)
          | "impl" ->
              listItem name "impls" located;
              put ("/" ^ name) body
          | _ ->
              find kind name id;
              put ("/" ^ kind ^ "/get/with-location/" ^ id) located)
      | row -> Crash.crash ("Invalid package fixture: " ^ J.to_string row))
    rows;
  M.iter
    (fun name entries ->
      let listing =
        `Assoc
          (List.map
             (fun field ->
               ( field,
                 `List
                   (List.filter_map
                      (fun (key, value) ->
                        if key = field then Some value else None)
                      entries) ))
             [
               "submodules";
               "types";
               "values";
               "fns";
               "traits";
               "impls";
               "tests";
             ])
      in
      put ("/" ^ name) listing)
    !listings;
  !paths

(* Each inventory gets a private response database. Never share answers between
   tests with different implementations at the same package location. *)
let prepare directory fixture =
  let cachePath = Filename.temp_file "dark-package-" ".sqlite3" in
  at_exit (fun () -> Sys.remove cachePath);
  let responses = responses (rows directory fixture) in
  M.iter
    (fun path body ->
      let status, text =
        match body with None -> (404, "") | Some s -> (200, s)
      in
      PackageIO.cacheWrite cachePath ("http://127.0.0.1" ^ path) status text)
    responses;
  {
    PackageManager.server = "http://127.0.0.1:1/";
    cachePath = Some cachePath;
    readsPath = None;
  }

let offline =
  let lock = Mutex.create () and fixtures = Hashtbl.create 5 in
  fun directory fixture ->
    Mutex.protect lock (fun () ->
        match Hashtbl.find_opt fixtures (directory, fixture) with
        | Some config -> config
        | None ->
            let config = prepare directory fixture in
            Hashtbl.add fixtures (directory, fixture) config;
            config)
