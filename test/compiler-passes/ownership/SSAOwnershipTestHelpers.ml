(* SSAOwnershipTestHelpers.ml - Exercise ownership insertion on the production CFG. *)
[@@@warning "-4-42"]

open Dark_compiler

let construct ctx func = SSAANF.constructFunction (ANF.VarGen 10000) ctx func

let transform ctx func =
  Result.map
    (fun ssa ->
      let ordinary, _ = RcSSARefCountInsertion.loopStateParams ctx ssa in
      RcSSARefCountInsertion.insertBlockLocal ctx ordinary
        RcSSARefCountInsertion.Plain ssa)
    (construct ctx func)

let hasOperation predicate (func : SSAANF.functionDef) =
  SSAANF.LabelMap.exists
    (fun _ (block : SSAANF.block) ->
      List.exists
        (fun (_, operation) -> predicate operation)
        block.SSAANF.operations)
    func.SSAANF.blocks

let hasRefCountIncForTemp target =
  hasOperation (function
    | ANF.RefCountInc (ANF.Var id, _, _, _) when id = target -> true
    | _ -> false)

let hasRefCountDecForTemp target =
  hasOperation (function
    | ANF.RefCountDec (ANF.Var id, _, _, _) when id = target -> true
    | _ -> false)

let tryRefCountDecSourceTypeForTemp target (func : SSAANF.functionDef) =
  SSAANF.LabelMap.bindings func.SSAANF.blocks
  |> List.find_map (fun (_, (block : SSAANF.block)) ->
      List.find_map
        (function
          | _, ANF.RefCountDec (ANF.Var id, _, _, metadata) when id = target ->
              Option.bind metadata (fun value -> value.MemoryModel.sourceType)
          | _ -> None)
        block.SSAANF.operations)

let returningPaths (func : SSAANF.functionDef) =
  let rec follow visited operations label =
    if SSAANF.LabelMap.mem label visited then
      Crash.crash "Unexpected loop in ownership fixture";
    let visited = SSAANF.LabelMap.add label () visited in
    match SSAANF.LabelMap.find_opt label func.SSAANF.blocks with
    | None -> Crash.crash "Missing block in ownership fixture"
    | Some block -> (
        let operations = List.rev_append block.SSAANF.operations operations in
        match block.SSAANF.terminator with
        | SSAANF.Return value -> [ (List.rev operations, value) ]
        | SSAANF.Jump (target, _) -> follow visited operations target
        | SSAANF.Branch (_, yes, no) ->
            follow visited operations yes @ follow visited operations no)
  in
  follow SSAANF.LabelMap.empty [] func.SSAANF.entry
