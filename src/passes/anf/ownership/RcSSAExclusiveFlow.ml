(* RcSSAExclusiveFlow.ml - Propagate exclusive SSA values across branch and jump edges. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module V = ANFEffects.TempSet
module M = RcTypeFacts.TempMap
module B = S.LabelMap
module L = RcSSAValueLiveness

let analyze ~eligible ~initial (func : S.functionDef) block =
  let live = lazy (L.analyze func) in
  let lastUse result sources =
    match M.find_opt result (Lazy.force live).L.afterDefinition with
    | Some after -> V.disjoint sources after
    | None -> Crash.crash "Missing exclusive operation liveness"
  in
  (* Read all arguments before assigning the parameters. A swap can
       move both owners. Sending one value twice, or keeping its old name
       live beside the new one, destroys the proof for both names. *)
  let jump owners label args =
    if V.is_empty owners || args = [] then owners
    else
      let params, live =
        match
          ( B.find_opt label func.S.blocks,
            B.find_opt label (Lazy.force live).L.atEntry )
        with
        | Some target, Some ids -> (target.S.parameters, ids)
        | _ -> Crash.crash "Missing exclusive jump target"
      in
      let outer =
        List.fold_left
          (fun ids (p : A.typedParam) -> V.remove p.A.id ids)
          live params
      in
      let used, shared =
        List.fold_left
          (fun ((used, shared) as state) -> function
            | A.Var id when V.mem id used -> (used, V.add id shared)
            | A.Var id -> (V.add id used, shared)
            | _ -> state)
          (V.empty, outer) args
      in
      List.fold_left2
        (fun ids (p : A.typedParam) arg ->
          match arg with
          | A.Var src
            when eligible p.A.typ && V.mem src owners && not (V.mem src shared)
            ->
              V.add p.A.id ids
          | _ -> ids)
        (V.diff (V.inter owners outer) used)
        params args
  in
  (* A branch can use the same private input once on either path. At
       joins intersect the evidence from every reachable predecessor.
       Reprocess the original operations when a backedge weakens it, and
       keep only the final facts for each block. *)
  let rec visit seen = function
    | [] -> seen
    | (label, incoming) :: rest -> (
        match B.find_opt label seen with
        | Some (prior, _) when V.subset prior incoming -> visit seen rest
        | prior ->
            let incoming =
              match prior with
              | None -> incoming
              | Some (ids, _) -> V.inter ids incoming
            in
            let original =
              match B.find_opt label func.S.blocks with
              | Some b -> b
              | None -> Crash.crash "Missing exclusive block"
            in
            let owners, result = block ~lastUse incoming original in
            let seen = B.add label (incoming, result) seen in
            let todo =
              match original.S.terminator with
              | S.Return _ -> rest
              | S.Jump (label, args) -> (label, jump owners label args) :: rest
              | S.Branch (_, yes, no) -> (yes, owners) :: (no, owners) :: rest
            in
            visit seen todo)
  in
  B.map snd (visit B.empty [ (func.S.entry, initial) ])
