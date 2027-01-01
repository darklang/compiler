(* E2EDiscovery.ml - Discover every fixture and retain its per-test source metadata. *)
open Dark_compiler
module E = E2EFormat
module M = StringOrder.Map

type discoveries = (E.e2eTest list, string) result M.t

(* The on-disk list determines selection and order, including filtered runs.
   Store only test descriptions and per-file errors, never the parse trees. *)
let prepareLibrary ~recorder target input importedFiles =
  let requested = StringOrder.Set.of_list (Array.to_list importedFiles) in
  let sidecar =
    CompilerAnnotations.parseSidecar EmbeddedStdlib.upstreamAnnotations
  in
  let discovered = ref M.empty in
  let onUpstream relative parsed =
    let path = RepositoryTestFiles.scriptPath relative in
    if StringOrder.Set.mem path requested then
      let tests =
        Result.bind sidecar (fun annotations ->
            E.testsFromUpstream annotations path parsed)
      in
      discovered := M.add path tests !discovered
  in
  PreparedLibrary.compile ~recorder ~onUpstream PreparedLibrary.Tests target
    input
  |> Result.map (fun library -> (library, !discovered))

let testsForFile discovered file =
  match M.find_opt file discovered with
  | Some tests -> tests
  | None -> E.parseE2ETestFile file

let loadE2ETests ?(discovered = M.empty) files =
  let tests, errors =
    Array.fold_left
      (fun (tests, errors) file ->
        match testsForFile discovered file with
        | Ok parsed -> (List.rev_append parsed tests, errors)
        | Error message -> (tests, (file, message) :: errors))
      ([], []) files
  in
  (Array.of_list (List.rev tests), List.rev errors)
