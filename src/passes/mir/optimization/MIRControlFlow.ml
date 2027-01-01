(* MIRControlFlow.ml - Simplify MIR branches, joins, and unreachable blocks. *)
[@@@warning "-4"]

open MIR
module S = MIRGraphAnalysis
module F = MIROptimizationFacts
module C = MIRCopyPropagation

let labelText (Label name) =
  StructuralFormat.format
    (StructuralFormat.Union ("Label", [ StructuralFormat.Text name ]))

(*
   Merge a block ending in an unconditional jump with its sole-predecessor
   successor. Successor phis become copies, while phi edges leaving the merged
   block are relabeled to preserve their predecessor identity.
*)
let mergeLinearBlocks (cfg : cfg) =
  let rec merge current changed =
    let predecessors = S.buildPredecessors current in
    let candidate =
      LabelMap.bindings current.blocks
      |> List.find_map (fun (source, block) ->
          match block.terminator with
          | Jump successor
            when successor <> source && successor <> current.entry -> (
              match
                ( LabelMap.find_opt successor predecessors,
                  LabelMap.find_opt successor current.blocks )
              with
              | Some [ predecessor ], Some next
                when predecessor = source
                     && List.for_all
                          (function
                            | Phi (_, [ (_, from) ], _) -> from = source
                            | Phi _ -> false
                            | _ -> true)
                          next.instrs ->
                  Some (source, block, successor, next)
              | _ -> None)
          | _ -> None)
    in
    match candidate with
    | None -> (current, changed)
    | Some (source, block, successor, next) ->
        let instrs =
          List.map
            (function
              | Phi (dest, [ (operand, from) ], typ) when from = source ->
                  Mov (dest, operand, typ)
              | Phi _ ->
                  Crash.crash
                    ("mergeLinearBlocks: invalid phi in sole-predecessor block "
                   ^ labelText successor)
              | instruction -> instruction)
            next.instrs
        in
        let block =
          {
            block with
            instrs = block.instrs @ instrs;
            terminator = next.terminator;
          }
        in
        let blocks =
          LabelMap.remove successor current.blocks
          |> LabelMap.add source block
          |> LabelMap.map (fun block ->
              let instrs =
                List.map
                  (function
                    | Phi (dest, sources, typ) ->
                        Phi
                          ( dest,
                            List.map
                              (fun (operand, from) ->
                                ( operand,
                                  if from = successor then source else from ))
                              sources,
                            typ )
                    | instruction -> instruction)
                  block.instrs
              in
              { block with instrs })
        in
        merge { current with blocks } true
  in
  merge cfg false

(*
   CFG Simplification: Remove empty blocks (just a jump)
   Find blocks that only contain a Jump
   Don't remove entry block
   Distinct empty predecessors may carry different phi values.
   Redirect jumps through empty blocks (follow chains)
   Also update phi sources
*)
let simplifyEmptyBlocks (cfg : cfg) =
  let phiSources =
    LabelMap.fold
      (fun _ block sources ->
        List.fold_left
          (fun sources instruction ->
            match instruction with
            | Phi (_, edges, _) when List.length edges > 1 ->
                List.fold_left
                  (fun sources (_, from) -> LabelSet.add from sources)
                  sources edges
            | _ -> sources)
          sources block.instrs)
      cfg.blocks LabelSet.empty
  in
  let empty =
    LabelMap.filter
      (fun label block ->
        label <> cfg.entry
        && (not (LabelSet.mem label phiSources))
        && block.instrs = []
        && match block.terminator with Jump _ -> true | _ -> false)
      cfg.blocks
    |> LabelMap.map (fun block ->
        match block.terminator with
        | Jump target -> target
        | _ -> Crash.crash "Expected Jump")
  in
  if LabelMap.is_empty empty then (cfg, false)
  else
    let predecessors = S.buildPredecessors cfg in
    let redirect label =
      let rec follow seen current =
        if LabelSet.mem current seen then current
        else
          match LabelMap.find_opt current empty with
          | None -> current
          | Some next -> follow (LabelSet.add current seen) next
      in
      follow LabelSet.empty label
    in
    let replacement label =
      let rec collect seen current =
        if LabelSet.mem current seen then []
        else if LabelMap.mem current empty then
          List.concat_map
            (collect (LabelSet.add current seen))
            (Option.value ~default:[] (LabelMap.find_opt current predecessors))
        else [ current ]
      in
      let _, distinct =
        List.fold_left
          (fun (seen, distinct) label ->
            if LabelSet.mem label seen then (seen, distinct)
            else (LabelSet.add label seen, label :: distinct))
          (LabelSet.empty, [])
          (collect LabelSet.empty label)
      in
      match List.rev distinct with
      | [] ->
          Crash.crash
            ("simplifyEmptyBlocks: no remaining predecessor for phi source "
           ^ labelText label)
      | labels -> labels
    in
    let blocks =
      LabelMap.filter (fun label _ -> not (LabelMap.mem label empty)) cfg.blocks
      |> LabelMap.map (fun block ->
          let terminator =
            match block.terminator with
            | Jump target -> Jump (redirect target)
            | Branch (condition, yes, no) ->
                Branch (condition, redirect yes, redirect no)
            | Ret operand -> Ret operand
          in
          let instrs =
            List.map
              (function
                | Phi (dest, sources, typ) ->
                    Phi
                      ( dest,
                        List.concat_map
                          (fun (operand, label) ->
                            List.map
                              (fun label -> (operand, label))
                              (replacement label))
                          sources,
                        typ )
                | instruction -> instruction)
              block.instrs
          in
          { block with instrs; terminator })
    in
    ({ cfg with blocks }, true)

(*
   Simplify join blocks that only return a phi-selected value.
   Pattern:
   pred1: ...; Jump join
   pred2: ...; Jump join
   join:
   p <- Phi([(v1, pred1), (v2, pred2)])
   Ret p
   Becomes:
   pred1: ...; Ret v1
   pred2: ...; Ret v2
   and removes `join`.
   Most functions have no return-phi join. Avoid constructing a complete
   predecessor map on every fixed-point iteration until a block can
   actually match the transformation.
   Require exact predecessor/source match and direct jumps to join.
   A predecessor may feed multiple candidate joins only in impossible CFGs
   (single terminator), so pick the matching join by current terminator.
*)
let simplifyRetPhiJoinLayer (cfg : cfg) =
  let potential =
    LabelMap.bindings cfg.blocks
    |> List.filter (fun (_, block) ->
        match block.terminator with
        | Ret (Register _) ->
            List.exists (function Phi _ -> true | _ -> false) block.instrs
        | _ -> false)
  in
  let predecessors =
    if potential = [] then LabelMap.empty else S.buildPredecessors cfg
  in
  let candidates =
    potential
    |> List.filter_map (fun (join, block) ->
        match block.terminator with
        | Ret (Register returned) -> (
            let copies =
              List.fold_left
                (fun copies instruction ->
                  match instruction with
                  | Mov (dest, source, _) -> VRegMap.add dest source copies
                  | _ -> copies)
                VRegMap.empty block.instrs
            in
            let returned = C.resolveCopy copies (Register returned) in
            let phis, others =
              List.partition
                (function
                  | Phi (dest, _, _) -> returned = Register dest | _ -> false)
                block.instrs
            in
            match phis with
            | [ Phi (_, sources, _) ]
              when List.for_all
                     (fun instruction -> not (F.hasSideEffects instruction))
                     others ->
                let preds =
                  Option.value ~default:[] (LabelMap.find_opt join predecessors)
                in
                let allJump =
                  List.for_all
                    (fun predecessor ->
                      match LabelMap.find_opt predecessor cfg.blocks with
                      | Some block -> (
                          match block.terminator with
                          | Jump target -> target = join
                          | _ -> false)
                      | None -> false)
                    preds
                in
                if
                  LabelSet.equal (LabelSet.of_list preds)
                    (LabelSet.of_list (List.map snd sources))
                  && allJump
                then
                  Some
                    ( join,
                      LabelMap.of_list
                        (List.map
                           (fun (operand, label) -> (label, operand))
                           sources) )
                else None
            | _ -> None)
        | _ -> None)
    |> LabelMap.of_list
  in
  if LabelMap.is_empty candidates then (cfg, false)
  else
    let joins =
      LabelSet.of_list (List.map fst (LabelMap.bindings candidates))
    in
    let preds =
      LabelMap.fold
        (fun _ sources preds ->
          LabelMap.fold
            (fun label _ preds -> LabelSet.add label preds)
            sources preds)
        candidates LabelSet.empty
    in
    let blocks =
      LabelMap.filter (fun label _ -> not (LabelSet.mem label joins)) cfg.blocks
      |> LabelMap.mapi (fun label block ->
          if LabelSet.mem label preds then
            match block.terminator with
            | Jump target -> (
                match LabelMap.find_opt target candidates with
                | Some sources -> (
                    match LabelMap.find_opt label sources with
                    | Some operand -> { block with terminator = Ret operand }
                    | None -> block)
                | None -> block)
            | _ -> block
          else block)
    in
    ({ cfg with blocks }, true)

let simplifyRetPhiJoins cfg =
  let rec collapse current changed =
    match simplifyRetPhiJoinLayer current with
    | next, true -> collapse next true
    | next, false -> (next, changed)
  in
  collapse cfg false

(* Equal leaf computations can share one return path. Renaming is local to
   the two blocks, so a phi or a call is outside this comparison. *)
let equivalentReturns left right =
  let equalOperand left right =
    match (left, right) with
    | FloatSymbol a, FloatSymbol b ->
        Int64.bits_of_float a = Int64.bits_of_float b
    | _ -> left = right
  in
  let leftTerminator = left.terminator and rightTerminator = right.terminator in
  let rec compareInstructions copies left right =
    match (left, right) with
    | [], [] -> (
        match
          (leftTerminator, C.propagateCopyTerminator copies rightTerminator)
        with
        | Ret left, Ret right -> equalOperand left right
        | _ -> false)
    | left :: leftRest, right :: rightRest -> (
        let right = C.propagateCopyInstr copies right in
        let pair =
          match (left, right) with
          | Mov (a, x, typ), Mov (b, y, other)
            when equalOperand x y && typ = other ->
              Some (a, b)
          | BinOp (a, op, x, y, typ), BinOp (b, other, p, q, rightType)
            when op = other && equalOperand x p && equalOperand y q
                 && typ = rightType ->
              Some (a, b)
          | UnaryOp (a, op, x), UnaryOp (b, other, y)
            when op = other && equalOperand x y ->
              Some (a, b)
          | _ -> None
        in
        match pair with
        | Some (a, b) ->
            compareInstructions
              (VRegMap.add b (Register a) copies)
              leftRest rightRest
        | None -> false)
    | _ -> false
  in
  match (leftTerminator, rightTerminator) with
  | Ret _, Ret _ -> compareInstructions VRegMap.empty left.instrs right.instrs
  | _ -> false

let eliminateDeadBranches (cfg : cfg) =
  (* An empty region can be bypassed when all paths reach the same block.
     An empty cycle can run forever, so it deliberately has no destination. *)
  let rec destination seen cache label =
    match LabelMap.find_opt label cache with
    | Some result -> (result, cache)
    | None when LabelSet.mem label seen -> (None, cache)
    | None ->
        let seen = LabelSet.add label seen in
        let result, cache =
          match LabelMap.find_opt label cfg.blocks with
          | Some { instrs = []; terminator = Jump target; _ } ->
              destination seen cache target
          | Some { instrs = []; terminator = Branch (_, yes, no); _ } ->
              let a, cache = destination seen cache yes in
              let b, cache = destination seen cache no in
              ((if a = b then a else None), cache)
          | Some { instrs = Phi _ :: _; _ } | None -> (None, cache)
          | Some _ -> (Some label, cache)
        in
        (result, LabelMap.add label result cache)
  in
  (* Adjacent match arms can reuse a tag or length test after CSE. Only
     redirect the edge that established the answer. Other predecessors
     may have failed a guard, and a phi would need a new incoming edge. *)
  let follow tested outcome target =
    match LabelMap.find_opt target cfg.blocks with
    | Some { instrs = []; terminator = Branch (Register other, yes, no); _ }
      when tested = other -> (
        let next = if outcome then yes else no in
        match LabelMap.find_opt next cfg.blocks with
        | Some block
          when not
                 (List.exists
                    (function Phi _ -> true | _ -> false)
                    block.instrs) ->
            next
        | _ -> target)
    | _ -> target
  in
  let blocks, _, changed =
    LabelMap.fold
      (fun label block (blocks, cache, changed) ->
        let target, cache =
          match block.terminator with
          | Branch (_, yes, no) when yes <> no -> (
              let a, cache = destination LabelSet.empty cache yes in
              let b, cache = destination LabelSet.empty cache no in
              match (a, b) with
              | Some x, Some y when x = y && x <> label -> (Some x, cache)
              | Some x, Some y when x <> label && y <> label -> (
                  match
                    ( LabelMap.find_opt x cfg.blocks,
                      LabelMap.find_opt y cfg.blocks )
                  with
                  | Some left, Some right when equivalentReturns left right ->
                      (Some x, cache)
                  | _ -> (None, cache))
              | _ -> (None, cache))
          | _ -> (None, cache)
        in
        match target with
        | Some target ->
            ( LabelMap.add label { block with terminator = Jump target } blocks,
              cache,
              true )
        | None ->
            let block, changed =
              match block.terminator with
              | Branch ((Register tested as cond), yes, no) when yes <> no ->
                  let onTrue = follow tested true yes in
                  let onFalse = follow tested false no in
                  if onTrue = yes && onFalse = no then (block, changed)
                  else
                    let terminator =
                      if onTrue = onFalse then Jump onTrue
                      else Branch (cond, onTrue, onFalse)
                    in
                    ({ block with terminator }, true)
              | _ -> (block, changed)
            in
            (LabelMap.add label block blocks, cache, changed))
      cfg.blocks
      (LabelMap.empty, LabelMap.empty, false)
  in
  ({ cfg with blocks }, changed)
