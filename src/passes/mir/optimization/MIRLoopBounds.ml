(* MIRLoopBounds.ml - Remove integer bounds comparisons proved by a loop guard. *)
[@@@warning "-4"]

open MIR
module F = MIROptimizationFacts
module T = MIRLoopTopology
module C = MIRCopyPropagation

type bound = { index : vReg; limit : operand; body : label; nonnegative : bool }

(* Express a successful guard as a strict signed upper bound. *)
let strictUpperBound truth op left right =
  match (truth, op, left, right) with
  | true, Lt, Register index, limit
  | false, Gte, Register index, limit
  | true, Gt, limit, Register index
  | false, Lte, limit, Register index ->
      Some (index, limit)
  | _ -> None

let apply (topology : T.loopTopology) dominators (cfg : cfg) =
  let copies = lazy (C.buildCopyMap cfg |> C.resolveCopyMap) in
  let resolve operand = C.resolveCopy (Lazy.force copies) operand in
  let definitions =
    lazy
      (LabelMap.fold
         (fun _ block known ->
           List.fold_left
             (fun known instruction ->
               match F.getInstrDest instruction with
               | Some dest -> VRegMap.add dest instruction known
               | None -> known)
             known block.instrs)
         cfg.blocks VRegMap.empty)
  in
  let rec comparisons truth condition =
    match resolve condition with
    | Register reg -> (
        match VRegMap.find_opt reg (Lazy.force definitions) with
        | Some (BinOp (_, And, left, right, AST.TBool)) when truth ->
            comparisons truth left @ comparisons truth right
        | Some (BinOp (_, Or, left, right, AST.TBool)) when not truth ->
            comparisons truth left @ comparisons truth right
        | Some (UnaryOp (_, Not, operand)) -> comparisons (not truth) operand
        | Some (BinOp (_, op, left, right, AST.TInt64)) ->
            Option.to_list
              (strictUpperBound truth op (resolve left) (resolve right))
        | _ -> [])
    | _ -> []
  in
  let nonnegative body blocks index sources =
    let hasEntry =
      List.exists (fun (_, pred) -> not (LabelSet.mem pred blocks)) sources
    in
    hasEntry
    && List.for_all
         (fun (incoming, pred) ->
           match (LabelSet.mem pred blocks, resolve incoming) with
           | false, Int64Const value -> value >= 0L
           | true, Register reg
             when T.dominates cfg.entry (Lazy.force dominators) body pred -> (
               match VRegMap.find_opt reg (Lazy.force definitions) with
               | Some (BinOp (_, Add, left, right, AST.TInt64)) ->
                   let left = resolve left and right = resolve right in
                   (left = Register index && right = Int64Const 1L)
                   || (right = Register index && left = Int64Const 1L)
               | _ -> false)
           | _ -> false)
         sources
  in
  let loopBounds header blocks =
    match LabelMap.find_opt header cfg.blocks with
    | Some { terminator = Branch (condition, yes, no); instrs; _ }
      when LabelSet.mem yes blocks <> LabelSet.mem no blocks
           && List.exists
                (function Phi (_, _, Some AST.TInt64) -> true | _ -> false)
                instrs ->
        let truth = LabelSet.mem yes blocks in
        let body = if truth then yes else no in
        let guardedEntry =
          body <> header
          && List.for_all
               (fun from ->
                 from = header
                 || T.dominates cfg.entry (Lazy.force dominators) body from)
               (Option.value ~default:[]
                  (LabelMap.find_opt body topology.T.predecessors))
        in
        if not guardedEntry then []
        else
          comparisons truth condition
          |> List.filter_map (fun (index, limit) ->
              List.find_map
                (function
                  | Phi (dest, sources, Some AST.TInt64) when dest = index ->
                      (* The guard gives index < limit <= max_int, so adding
                        one on a backedge cannot wrap a nonnegative index. *)
                      Some
                        {
                          index;
                          limit;
                          body;
                          nonnegative = nonnegative body blocks index sources;
                        }
                  | _ -> None)
                instrs)
    | _ -> []
  in
  let prove label bound op left right =
    if T.dominates cfg.entry (Lazy.force dominators) bound.body label then
      if strictUpperBound true op left right = Some (bound.index, bound.limit)
      then Some true
      else if
        strictUpperBound false op left right = Some (bound.index, bound.limit)
      then Some false
      else if bound.nonnegative then
        if
          strictUpperBound true op left right = Some (bound.index, Int64Const 0L)
        then Some false
        else if
          strictUpperBound false op left right
          = Some (bound.index, Int64Const 0L)
        then Some true
        else None
      else None
    else None
  in
  LabelMap.fold
    (fun header loop (cfg, changed) ->
      let bounds = loopBounds header loop in
      if bounds = [] then (cfg, changed)
      else
        let blocks, changed =
          LabelSet.fold
            (fun label ((blocks, changed) as state) ->
              match LabelMap.find_opt label blocks with
              | None -> state
              | Some block ->
                  let instrs =
                    List.map
                      (function
                        | BinOp (dest, op, left, right, AST.TInt64) as
                          instruction -> (
                            match
                              List.find_map
                                (fun bound ->
                                  prove label bound op (resolve left)
                                    (resolve right))
                                bounds
                            with
                            | Some value ->
                                Mov (dest, BoolConst value, Some AST.TBool)
                            | None -> instruction)
                        | instruction -> instruction)
                      block.instrs
                  in
                  ( LabelMap.add label { block with instrs } blocks,
                    changed || compare instrs block.instrs <> 0 ))
            loop (cfg.blocks, changed)
        in
        ({ cfg with blocks }, changed))
    topology.T.loops (cfg, false)
