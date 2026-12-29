(* UpstreamSelection.ml - Apply the pinned declaration choices in the requested library scope. *)
[@@@warning "-4"]

module W = WrittenTypes
module S = SourceSelection
module M = StringOrder.Map

type checked = {
  program : CheckedAST.program;
  environment : WrittenChecking.environment;
  testHelpers : StringOrder.Set.t;
}

(* Every selected impl by the name its methods are checked under. *)
let implementations includeFile (chosen : S.node list) =
  List.fold_left
    (fun (ordinal, found) (node : S.node) ->
      match node.S.declaration with
      | W.DImpl impl ->
          ( ordinal + 1,
            if not (includeFile node.S.file) then found
            else
              M.add
                (String.concat "."
                   (WrittenTraitSupport.implementationPath node.S.path impl
                      ordinal))
                node found )
      | _ -> (ordinal, found))
    (0, M.empty) chosen
  |> snd

let isTestFile path = Text.contains path "/tests/"

(* Use selected source origins, including the actual generated implementation
   paths. A module named Tests is not by itself a visibility boundary. *)
let testHelpers chosen =
  let add file name names =
    if isTestFile file then StringOrder.Set.add name names else names
  in
  let names =
    List.fold_left
      (fun names (node : S.node) -> add node.S.file node.S.name names)
      StringOrder.Set.empty chosen
  in
  M.fold
    (fun name _ -> StringOrder.Set.add name)
    (implementations isTestFile chosen)
    names

let check ~roots ~supplements sources =
  let ( let* ) = Result.bind in
  let* selected = S.choose ~roots ~supplements ~sources in
  let* program, environment = S.check selected in
  Ok { program; environment; testHelpers = testHelpers selected.S.chosen }
