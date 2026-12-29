(* ControlFlowDominators.ml - Compute immediate dominators for SSA and MIR. *)
module Make (LM : Map.S) = struct
  (*
   Cooper-Harvey-Kennedy converges quickly when blocks are visited in
   reverse postorder. Keep the DFS stack explicit because generated test
   functions can contain thousands of blocks.
   Mapping entry to itself gives intersect a sentinel root. Remove it from
   the public result after the fixed point settles.
*)
  let compute ~entry ~successors blocks predecessors =
    let rec order work visited reversed =
      match work with
      | [] -> reversed
      | (label, expanded) :: rest ->
          if expanded then order rest visited (label :: reversed)
          else if LM.mem label visited then order rest visited reversed
          else
            let successors =
              match LM.find_opt label blocks with
              | None -> []
              | Some block -> successors block
            in
            order
              (List.map (fun label -> (label, false)) successors
              @ ((label, true) :: rest))
              (LM.add label () visited) reversed
    in
    let reversePostorder =
      order [ (entry, false) ] LM.empty []
      |> List.filter (fun label -> LM.mem label blocks)
    in
    let positions =
      LM.of_list
        (List.mapi (fun index label -> (label, index)) reversePostorder)
    in
    let position label =
      match LM.find_opt label positions with
      | Some position -> position
      | None ->
          Crash.crash "Missing reverse-postorder position for reachable block"
    in
    let parent dominators label =
      match LM.find_opt label dominators with
      | Some parent -> parent
      | None -> Crash.crash "Missing immediate dominator for processed block"
    in
    let rec intersect dominators left right =
      if left = right then left
      else if position left > position right then
        intersect dominators (parent dominators left) right
      else intersect dominators left (parent dominators right)
    in
    let rec converge labels dominators =
      let changed, updated =
        List.fold_left
          (fun (changed, current) label ->
            let processed =
              Option.value ~default:[] (LM.find_opt label predecessors)
              |> List.filter (fun label -> LM.mem label current)
            in
            match processed with
            | [] -> (changed, current)
            | first :: rest -> (
                let immediate = List.fold_left (intersect current) first rest in
                match LM.find_opt label current with
                | Some old when old = immediate -> (changed, current)
                | _ -> (true, LM.add label immediate current)))
          (false, dominators) labels
      in
      if changed then converge labels updated else updated
    in
    match reversePostorder with
    | [] -> LM.empty
    | _ :: labels ->
        LM.remove entry (converge labels (LM.singleton entry entry))

  let tree dominators =
    LM.fold
      (fun label parent tree ->
        LM.add parent
          (label :: Option.value ~default:[] (LM.find_opt parent tree))
          tree)
      dominators LM.empty
end
