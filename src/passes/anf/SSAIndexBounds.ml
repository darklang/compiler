(* SSAIndexBounds.ml - Reuse signed index proofs after checked accesses are inlined. *)

[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap
module F = FunctionIdMap

let ( let* ) = Option.bind
let int value = A.IntLiteral (A.Int64 value)
let zero = int 0L

let family prefix name =
  name = prefix || String.starts_with ~prefix:(prefix ^ "_") name

type extent = { receiver : A.atom; length : AST.functionId }
type relation = { index : A.atom; limit : A.atom; below : bool }
type edgeFacts = { target : S.label; facts : relation list }
type requirement = { counter : A.atom; limit : A.atom; extent : extent }

let order op index limit =
  match op with
  | A.Lt -> Some { index; limit; below = true }
  | A.Gte -> Some { index; limit; below = false }
  | A.Gt -> Some { index = limit; limit = index; below = true }
  | A.Lte -> Some { index = limit; limit = index; below = false }
  | _ -> None

let hasLength names stringLength = function
  | A.Call (callee, [ _ ]) | A.BorrowedCall (callee, [ _ ]) ->
      F.containsKey callee names
  | A.RawGet (_, A.IntLiteral (A.Int64 8L), Some AST.TInt64) ->
      Option.is_some stringLength
  | _ -> false

let analyze names stringLength (func : S.functionDef) =
  let definitions =
    S.LabelMap.fold
      (fun _ block defs ->
        List.fold_left
          (fun defs (id, expr) -> M.add id expr defs)
          defs block.S.operations)
      func.S.blocks M.empty
  in
  let rec resolve = function
    | A.Var id as value -> (
        match M.find_opt id definitions with
        | Some (A.Atom alias) -> resolve alias
        | _ -> value)
    | value -> value
  in
  let definition value =
    match resolve value with A.Var id -> M.find_opt id definitions | _ -> None
  in
  let extent value =
    match definition value with
    | Some
        (A.Call (length, [ receiver ]) | A.BorrowedCall (length, [ receiver ]))
      when F.containsKey length names ->
        Some { receiver = resolve receiver; length }
    | Some (A.RawGet (ptr, A.IntLiteral (A.Int64 8L), Some AST.TInt64)) -> (
        let* length = stringLength in
        match definition ptr with
        | Some (A.StringToRawPtr receiver) ->
            Some { receiver = resolve receiver; length }
        | _ -> None)
    | _ -> None
  in
  let parameters =
    List.map
      (fun (param : A.typedParam) -> (param.A.id, param.A.typ))
      func.S.typedParams
  in
  let rec signed value =
    match resolve value with
    | A.IntLiteral (A.Int64 _) -> true
    | A.Var id -> (
        match M.find_opt id func.S.freshValueTypes with
        | Some typ -> typ = AST.TInt64
        | None -> (
            match List.assoc_opt id parameters with
            | Some typ -> typ = AST.TInt64
            | None -> (
                match definition (A.Var id) with
                | Some (A.TypedAtom (_, typ)) -> typ = AST.TInt64
                | Some (A.Prim ((A.Add | A.Sub | A.Div | A.Mod), left, right))
                  ->
                    signed left && signed right
                | _ -> Option.is_some (extent (A.Var id)))))
    | _ -> false
  in
  let comparison op left right =
    if signed left && signed right then order op (resolve left) (resolve right)
    else None
  in
  let rec facts truth condition =
    match definition condition with
    | Some (A.Prim (A.And, left, right)) when truth ->
        facts truth left @ facts truth right
    | Some (A.Prim (A.Or, left, right)) when not truth ->
        facts truth left @ facts truth right
    | Some (A.UnaryPrim (A.Not, value)) -> facts (not truth) value
    | Some (A.Prim (op, left, right)) ->
        Option.to_list
          (Option.map
             (fun rel -> { rel with below = rel.below = truth })
             (comparison op left right))
    | _ -> []
  in
  let same a b =
    a = b
    || match (extent a, extent b) with Some a, Some b -> a = b | _ -> false
  in
  (resolve, definition, extent, parameters, comparison, facts, same)

let optimize names stringLength version (func : S.functionDef) =
  if
    not
      (S.LabelMap.exists
         (fun _ block ->
           List.exists
             (fun (_, expr) -> hasLength names stringLength expr)
             block.S.operations)
         func.S.blocks)
  then None
  else
    let resolve, definition, extent, parameters, comparison, facts, same =
      analyze names stringLength func
    in
    let intervals = lazy (SSAOptimization.dominanceIntervals func) in
    let incoming = lazy (SSAOptimization.predecessorCounts func) in
    let dominates source dest =
      match
        ( S.LabelMap.find_opt source (Lazy.force intervals),
          S.LabelMap.find_opt dest (Lazy.force intervals) )
      with
      | Some (start, stop), Some (position, _) ->
          start <= position && position < stop
      | _ -> false
    in
    let knownEdge target =
      S.LabelMap.find_opt target (Lazy.force incoming) = Some 1
    in
    let edges =
      lazy
        (S.LabelMap.fold
           (fun _ block edges ->
             match block.S.terminator with
             | S.Branch (condition, yes, no) when yes <> no ->
                 let add target truth edges =
                   let facts = facts truth condition in
                   if facts <> [] && knownEdge target then
                     { target; facts } :: edges
                   else edges
                 in
                 add yes true (add no false edges)
             | _ -> edges)
           func.S.blocks [])
    in
    let premises label =
      List.concat_map
        (fun edge -> if dominates edge.target label then edge.facts else [])
        (Lazy.force edges)
    in
    let established known rel =
      List.find_map
        (fun fact ->
          if same fact.index rel.index && same fact.limit rel.limit then
            Some (rel.below = fact.below)
          else None)
        known
    in
    let rewriteBlocks prove =
      S.LabelMap.fold
        (fun label block (blocks, count) ->
          let known = lazy (premises label) in
          let count, operations =
            List.fold_left_map
              (fun count (id, expr) ->
                let folded =
                  match expr with
                  | A.Prim (op, left, right) -> (
                      let* rel = comparison op left right in
                      if rel.limit <> zero && Option.is_none (extent rel.limit)
                      then None
                      else
                        match established (Lazy.force known) rel with
                        | Some _ as result -> result
                        | None -> prove label rel)
                  | _ -> None
                in
                match folded with
                | Some value -> (count + 1, (id, A.Atom (A.BoolLiteral value)))
                | None -> (count, (id, expr)))
              count block.S.operations
          in
          (S.LabelMap.add label { block with S.operations } blocks, count))
        func.S.blocks (S.LabelMap.empty, 0)
    in
    let local, localCount = rewriteBlocks (fun _ _ -> None) in
    let attempt () =
      let* body = S.LabelMap.find_opt func.S.entry func.S.blocks in
      let* edges =
        match body.S.terminator with
        | S.Branch (condition, yes, no) when yes <> no ->
            Some [ (yes, facts true condition); (no, facts false condition) ]
        | _ -> None
      in
      let stableAtom = function
        | A.Var id -> List.mem_assoc id parameters
        | A.IntLiteral (A.Int64 _) -> true
        | _ -> false
      in
      let recursive =
        S.LabelMap.fold
          (fun label block calls ->
            List.fold_left
              (fun calls (id, expr) ->
                match expr with
                | (A.Call (target, args) | A.BorrowedCall (target, args))
                  when target = func.S.id ->
                    (label, block.S.terminator, id, args) :: calls
                | _ -> calls)
              calls block.S.operations)
          func.S.blocks []
      in
      if recursive = [] then None
      else
        let worker target facts =
          if not (knownEdge target) then None
          else
            let validCall (label, terminator, call, args) =
              dominates target label
              && List.length args = List.length parameters
              &&
              match terminator with
              | S.Return value -> resolve value = A.Var call
              | _ -> false
            in
            if not (List.for_all validCall recursive) then None
            else
              let actuals =
                List.map
                  (fun (_, _, _, args) ->
                    List.combine (List.map fst parameters)
                      (List.map resolve args))
                  recursive
              in
              let unchanged = function
                | A.Var id as value ->
                    List.for_all
                      (fun args -> List.assoc_opt id args = Some value)
                      actuals
                | A.IntLiteral (A.Int64 _) -> true
                | _ -> false
              in
              let tracks value =
                match value with
                | A.Var id when List.assoc_opt id parameters = Some AST.TInt64
                  ->
                    List.for_all
                      (fun args ->
                        match List.assoc_opt id args with
                        | Some next when next = value -> true
                        | Some next -> (
                            match definition next with
                            | Some (A.Prim (A.Add, left, right)) ->
                                (resolve left = value && resolve right = int 1L)
                                || resolve right = value
                                   && resolve left = int 1L
                            | _ -> false)
                        | None -> false)
                      actuals
                | _ -> false
              in
              let counters =
                List.filter_map
                  (fun fact ->
                    if
                      fact.below && stableAtom fact.limit
                      && unchanged fact.limit && tracks fact.index
                    then Some (fact.index, fact.limit)
                    else None)
                  facts
              in
              let requirements =
                S.LabelMap.fold
                  (fun label block requirements ->
                    if not (dominates target label) then requirements
                    else
                      List.fold_left
                        (fun requirements (_, expr) ->
                          let proof =
                            match expr with
                            | A.Prim (op, left, right) ->
                                let* rel = comparison op left right in
                                let* extent = extent rel.limit in
                                let* limit =
                                  List.assoc_opt rel.index counters
                                in
                                if
                                  stableAtom extent.receiver
                                  && unchanged extent.receiver
                                  && Option.is_none
                                       (established (premises label) rel)
                                then Some { counter = rel.index; limit; extent }
                                else None
                            | _ -> None
                          in
                          match proof with
                          | Some proof -> proof :: requirements
                          | None -> requirements)
                        requirements block.S.operations)
                  func.S.blocks []
                |> List.sort_uniq compare
              in
              if requirements = [] then None
              else
                let prove label rel =
                  if
                    dominates target label
                    && List.exists
                         (fun proof ->
                           proof.counter = rel.index
                           && (rel.limit = zero
                              || extent rel.limit = Some proof.extent))
                         requirements
                  then
                    Some (if rel.limit = zero then not rel.below else rel.below)
                  else None
                in
                let fastBlocks, _ = rewriteBlocks prove in
                Some (fastBlocks, requirements)
        in
        List.find_map (fun (target, facts) -> worker target facts) edges
    in
    match
      if version && S.LabelMap.cardinal func.S.blocks <= 48 then attempt ()
      else None
    with
    | None when localCount = 0 -> None
    | None -> Some [ { func with S.blocks = local } ]
    | Some (fastBlocks, requirements) -> (
        let fastName = func.S.name ^ "__index_in_bounds" in
        let slowName = func.S.name ^ "__index_checked" in
        let fast = AST.generatedFunctionId fastName
        and slow = AST.generatedFunctionId slowName in
        let rehome target name blocks =
          let blocks =
            S.LabelMap.map
              (fun block ->
                let operations =
                  List.map
                    (function
                      | id, A.Call (callee, args) when callee = func.S.id ->
                          (id, A.Call (target, args))
                      | id, A.BorrowedCall (callee, args)
                        when callee = func.S.id ->
                          (id, A.BorrowedCall (target, args))
                      | operation -> operation)
                    block.S.operations
                in
                { block with S.operations })
              blocks
          in
          { func with S.id = target; name; blocks }
        in
        let initial = (S.freshValueGenerator func, func.S.freshValueTypes) in
        let add expression typ (operations, state) =
          let ((id, _) as operation), state =
            SSAListBounds.bind expression typ state
          in
          (A.Var id, (operation :: operations, state))
        in
        let guard, (operations, state) =
          List.fold_left
            (fun (prior, state) proof ->
              let size, state =
                add
                  (A.Call (proof.extent.length, [ proof.extent.receiver ]))
                  AST.TInt64 state
              in
              let low, state =
                add (A.Prim (A.Gte, proof.counter, zero)) AST.TBool state
              in
              let high, state =
                add (A.Prim (A.Lte, proof.limit, size)) AST.TBool state
              in
              let check, state =
                add (A.Prim (A.And, low, high)) AST.TBool state
              in
              match prior with
              | None -> (Some check, state)
              | Some prior ->
                  let guard, state =
                    add (A.Prim (A.And, prior, check)) AST.TBool state
                  in
                  (Some guard, state))
            (None, ([], initial))
            requirements
        in
        match guard with
        | Some (A.Var guard) ->
            Some
              [
                SSAListBounds.versionedEntry func fast slow []
                  (List.rev operations) guard state;
                rehome fast fastName fastBlocks;
                rehome slow slowName local;
              ]
        | _ -> Crash.crash "SSA bounds: missing version guard")

let apply (context : ANFConstants.optimizeContext) options ~version functions =
  let names =
    StringOrder.Map.fold
      (fun name id names ->
        if
          name = "Darklang.Stdlib.String.__byteLength"
          || family "Darklang.Stdlib.List.__length" name
          || family "Darklang.Stdlib.List.length" name
        then F.add id () names
        else names)
      context.ANFConstants.functionIds F.empty
  in
  let stringLength =
    StringOrder.Map.find_opt "Darklang.Stdlib.String.__byteLength"
      context.ANFConstants.functionIds
  in
  List.concat_map
    (fun func ->
      match optimize names stringLength version func with
      | Some functions ->
          SSAOptimization.optimizeFunctions context options functions
      | None -> [ func ])
    functions
