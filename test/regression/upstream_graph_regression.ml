(* upstream_graph_regression.ml - A compiler upgrade can unlock transitive
   imports without rebuilding the graph or exposing incomplete declarations. *)
open Dark_compiler
module G = UpstreamGraph
module U = UpstreamSelection

let get = function Ok x -> x | Error message -> failwith message
let parse source = get (SourceInventory.parse ~reasons:[] source)

let upstream =
  parse
    {|module Example
let left(x: Int64): Int64 = Builtin.first(x)
let right(x: Int64): Int64 = Builtin.second(x)
let apply(f: Int64 -> Int64, x: Int64): Int64 = f(x)
let both(x: Int64): Int64 = apply(left, right(x))
let shadow(left: Int64): Int64 = left
let loopA(x: Int64): Int64 = loopB(x)
let loopB(x: Int64): Int64 = if true then left(x) else loopA(x)
let mixed(x: Int64): Int64 = apply(other, left(x))
let other(x: Int64): Int64 = Support.compute(x)
let callback(x: Int64): Int64 = apply(other, x)
type Box = { payload: Support.Payload }
let unbox(box: Box): Support.Payload = box.payload
|}

let () =
  let roots = [ "original.dark" ] in
  let sources = [ ("original.dark", upstream) ] in
  let graph =
    G.build sources |> G.encode ~revision:"fixture" |> G.decode |> get
  in
  let prepare files =
    let supplements =
      List.mapi
        (fun i source -> (string_of_int i ^ ".dark", parse source))
        files
    in
    let result, _ =
      get
        (U.check ~graph ~roots ~supplements:(List.map fst supplements)
           (sources @ supplements))
    in
    result.U.environment
  in
  let check environment shouldCompile expression =
    let entry = get (WrittenParsing.parse Validation.Script expression) in
    match
      WrittenChecking.checkSourceUnitsWithBase (Some environment) false true
        [ entry ]
    with
    | Ok _ when shouldCompile -> ()
    | Error error
      when (not shouldCompile)
           && Text.contains error "Unknown function or value" ->
        ()
    | Ok _ -> failwith ("Unexpectedly available: " ^ expression)
    | Error error -> failwith (expression ^ ": " ^ error)
  in
  let first = "module Builtin\nlet first(x: Int64): Int64 = x\n" in
  let second = "let second(x: Int64): Int64 = x\n" in
  let initial = prepare [] in
  check initial true "Example.shadow(1s64)";
  check initial false "Example.left(1s64)";
  check initial false "Example.both(1s64)";
  check initial false "Example.callback(1s64)";
  check initial false "Example.mixed(1s64)";
  check initial false "Example.loopA(1s64)";
  let replacement =
    prepare [ "module Example\nlet left(x: Int64): Int64 = x\n" ]
  in
  check replacement true "Example.loopA(1s64)";
  check initial false "Example.unbox";
  let partial = prepare [ first ] in
  check partial true "Example.left(1s64)";
  check partial false "Example.both(1s64)";
  let complete =
    prepare
      [
        first ^ second;
        "module Support\n\
         type Payload = { x: Int64 }\n\
         let compute(x: Int64): Int64 = x\n";
      ]
  in
  check complete true "Example.both(1s64)";
  check complete true "Example.callback(1s64)";
  check complete true "Example.mixed(1s64)";
  check complete true "Example.loopA(1s64)";
  check complete true "Example.unbox";
  match
    U.check ~graph ~roots ~supplements:[ "compiler.dark" ]
      (sources
      @ [
          ("compiler.dark", parse "module Support\nlet bad(): String = 1s64\n");
        ])
  with
  | Error message when Text.contains message "Support.bad" -> ()
  | Ok _ | Error _ -> failwith "Compiler-owned body error was hidden"
