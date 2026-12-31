(* UpstreamSelection.ml - Select live upstream providers and check their bodies once. *)
[@@@warning "-4"]

module W = WrittenTypes
module S = SourceSelection
open! S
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

module A = CompilerAnnotations
module I = SourceInventory
module C = CheckedAST
module Names = StringOrder.Set
module G = UpstreamGraph

let ( let* ) = Result.bind
let key file name = file ^ "\t" ^ name

(* Set the decided dispositions on a source's declarations; tests keep theirs. *)
let annotateWith roots decisions (file, (source : I.source)) =
  if not (M.mem file roots) then (file, source)
  else
    let entry (entry : I.entry) =
      if I.isTest entry.I.kind then entry
      else
        match M.find_opt (key file entry.I.name) decisions with
        | Some disposition -> { entry with I.disposition }
        | None -> { entry with I.disposition = A.Run }
    in
    (file, { source with I.entries = List.map entry source.I.entries })

(* A built-in type has the same identity in every module. *)
let builtinTarget (typ : W.typeReference) =
  match typ with
  | W.TList _ | W.TDict _ | W.TCustom _ | W.TVariable _ | W.TTuple _ | W.TFn _
    ->
      false
  | _ -> true

(* Two imported impls of one trait for one type, from different files, are one
   implementation: the trait is resolved, the members and docs left out. *)
let selectionKey traits (node : S.node) =
  match node.S.declaration with
  | W.DImpl impl -> (
      let spelling =
        List.map
          (fun ((part : W.identifier), _) -> part.W.name)
          impl.W.trait_.W.modules
        @ [ impl.W.trait_.W.typ.W.name ]
        |> String.concat "."
      in
      let candidates =
        NameResolution.candidateSpellings NameResolution.Type node.S.path
          spelling
        @
        if String.contains spelling '.' then []
        else [ "Darklang.Stdlib." ^ spelling ]
      in
      match List.find_opt (fun name -> M.mem name traits) candidates with
      | None -> "impl:" ^ node.S.name
      | Some identity ->
          let trait_ =
            {
              impl.W.trait_ with
              W.modules = [];
              typ = { impl.W.trait_.W.typ with W.name = identity };
            }
          in
          "impl:"
          ^ (if builtinTarget impl.W.forType then ""
             else String.concat "." node.S.path)
          ^ ":"
          ^ WrittenFormatter.syntaxKey
              {
                W.range = W.synthRange;
                declarations =
                  [
                    W.DImpl
                      { impl with W.trait_; members = []; description = "" };
                  ];
                exprsToEval = [];
              })
  | W.DFunction _ | W.DValue _ | W.DType _ | W.DTrait _ | W.DModule _
  | W.DTest _ | W.DAssertion _ | W.DExpr _ ->
      S.kind node.S.declaration ^ ":" ^ node.S.name

let providers upstream own =
  let traits =
    List.fold_left
      (fun traits (node : S.node) ->
        match node.S.declaration with
        | W.DTrait _ -> M.add node.S.name () traits
        | _ -> traits)
      M.empty (upstream @ own)
  in
  let ownNames =
    List.fold_left
      (fun found (node : S.node) ->
        M.add (S.kind node.S.declaration ^ ":" ^ node.S.name) node.S.file found)
      M.empty own
  in
  let replacements =
    List.fold_left
      (fun found (node : S.node) ->
        let replaceable =
          match node.S.declaration with
          | W.DFunction _ | W.DType _ | W.DValue _ -> true
          | _ -> false
        in
        match
          M.find_opt (S.kind node.S.declaration ^ ":" ^ node.S.name) ownNames
        with
        | Some file when replaceable ->
            M.add
              (key node.S.file node.S.name)
              (A.Replace
                 {
                   target = file ^ "#" ^ node.S.name;
                   reason = "compiler-implementation";
                 })
              found
        | Some _ | None -> found)
      M.empty upstream
  in
  (* Prefer compiler implementations, then the first imported copy. *)
  let groups =
    List.fold_left
      (fun groups (node : S.node) ->
        let group = selectionKey traits node in
        M.add group
          (Option.value (M.find_opt group groups) ~default:[] @ [ node ])
          groups)
      M.empty
      (List.filter
         (fun (n : S.node) ->
           match n.S.declaration with W.DImpl _ -> true | _ -> false)
         own
      @ upstream)
    |> M.filter (fun _ (copies : S.node list) ->
        List.length
          (List.sort_uniq compare
             (List.map (fun (n : S.node) -> n.S.file) copies))
        > 1)
  in
  let duplicates =
    M.fold
      (fun _ copies found ->
        match copies with
        | [] -> found
        | kept :: others ->
            List.fold_left
              (fun found (n : S.node) ->
                M.add (key n.S.file n.S.name)
                  (A.Blocked
                     {
                       reason = "duplicate";
                       diagnostic = Some ("Already selected from " ^ kept.S.file);
                     })
                  found)
              found others)
      groups M.empty
  in

  M.union (fun _ d _ -> Some d) duplicates replacements

let blocked reason diagnostic =
  A.Blocked { reason; diagnostic = Some diagnostic }

(* Signatures are visible before bodies are checked, including in recursive
   groups. Remove failed imports and all their dependents before publishing
   either the typed definitions or the lookup environment. *)
let finish calls failed program environment =
  let hidden = Names.of_list (List.map fst (M.bindings failed)) in
  let keep = function
    | C.FunctionDef f -> not (Names.mem f.C.name hidden)
    | C.ValueDef v -> not (Names.mem v.C.name hidden)
    | C.TypeDef _ | C.Expression _ -> true
  in
  let* environment, traits =
    WrittenChecking.withoutDeclarations hidden environment
  in
  let symbols = C.withTraitCatalog traits (C.programSymbols program) in
  Ok
    ( WrittenDeclarations.attachRecursiveGroups calls
        (C.programFromCheckedParts
           (symbols, List.filter keep (C.programTopLevels program))),
      environment )

let check ~graph ~roots ~supplements sources =
  let rootSet = M.of_list (List.map (fun root -> (root, ())) roots) in
  let nodes files =
    List.concat_map
      (fun file ->
        match List.assoc_opt file sources with
        | None -> []
        | Some source ->
            S.nodes file source
            |> List.filter (fun (n : S.node) ->
                match n.declaration with
                | W.DFunction _ | W.DType _ | W.DValue _ | W.DImpl _
                | W.DTrait _ ->
                    true
                | _ -> false))
      files
  in
  let upstream = nodes roots and own = nodes supplements in
  let decisions = providers upstream own in
  let imports =
    List.filter
      (fun (n : S.node) -> not (M.mem (key n.file n.name) decisions))
      upstream
  in
  let* dependencies, missing =
    G.prepare graph ~imports ~providers:(own @ imports)
  in
  let mark decisions failures =
    List.fold_left
      (fun decisions (n : S.node) ->
        match M.find_opt n.name failures with
        | Some diagnostic ->
            M.add (key n.file n.name)
              (blocked "upstream-dependency" diagnostic)
              decisions
        | None -> decisions)
      decisions imports
  in
  let annotate decisions = List.map (annotateWith rootSet decisions) sources in
  let decisions = mark decisions missing in
  let* selected = S.choose ~roots ~supplements ~sources:(annotate decisions) in
  let optional =
    List.fold_left
      (fun names (n : S.node) ->
        match n.declaration with
        | (W.DFunction _ | W.DValue _) when not (M.mem n.name missing) ->
            Names.add n.name names
        | _ -> names)
      Names.empty imports
  in
  let units = List.map snd selected.units in
  let* program, environment, errors =
    WrittenChecking.checkImports ~optional units
  in
  let calls = WrittenDeclarations.dependencies program in
  (* A caller can have both a missing builtin and a rejected dependency.
     Already omitted declarations have no body in this check. *)
  let failed =
    G.close (G.withChecked dependencies calls) errors
    |> M.filter (fun name _ -> not (M.mem name missing))
  in
  let* () =
    match
      M.choose_opt
        (M.filter (fun name _ -> not (Names.mem name optional)) failed)
    with
    | Some (name, reason) -> Error (name ^ ": " ^ reason)
    | None -> Ok ()
  in
  let* program, environment = finish calls failed program environment in
  let mismatches = SourceContracts.failures environment selected.contracts in
  (* An incompatible compiler definition is still a supplement with its own
     contract. Its upstream namesake cannot claim it as a replacement. *)
  let report () =
    let gaps = M.of_list mismatches |> M.union (fun _ e _ -> Some e) errors in
    let decisions =
      List.fold_left
        (fun decisions (n : S.node) ->
          match M.find_opt n.name gaps with
          | None -> decisions
          | Some diagnostic ->
              M.add (key n.file n.name)
                (blocked "compiler-gap" diagnostic)
                decisions)
        (mark decisions failed) upstream
    in
    annotate decisions
  in
  let testHelpers = testHelpers selected.chosen in
  let environment =
    WrittenChecking.rememberUnavailableDeclarations
      (M.filter (fun name _ -> Names.mem name testHelpers) errors)
      environment
  in
  Ok ({ program; environment; testHelpers }, report)
