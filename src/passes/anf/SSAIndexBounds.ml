(* SSAIndexBounds.ml - Reuse signed index proofs after checked accesses are inlined. *)

[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap
module F = FunctionIdMap

let ( let* ) = Option.bind
let int value = A.IntLiteral (A.Int64 value)
let zero = int 0L

type extent = { receiver : A.atom; length : AST.functionId }
type relation = { index : A.atom; limit : A.atom; below : bool }
type edgeFacts = { target : S.label; facts : relation list }
type invariant = Input of A.atom | Product of A.atom * A.atom

type loopLimit =
  | Before of A.atom * int64
  | Count of int64
  | Affine of { limit : A.atom; stride : A.atom; offset : invariant }

type requirement = {
  counter : A.atom;
  access : A.atom;
  upper : loopLimit;
  extent : extent;
}

let order op index limit =
  match op with
  | A.Lt -> Some { index; limit; below = true }
  | A.Gte -> Some { index; limit; below = false }
  | A.Gt -> Some { index = limit; limit = index; below = true }
  | A.Lte -> Some { index = limit; limit = index; below = false }
  | _ -> None

let hasLength names stringLength blobLength = function
  | A.Call (callee, [ _ ]) | A.BorrowedCall (callee, [ _ ]) ->
      F.containsKey callee names
  | A.RawGet (_, A.IntLiteral (A.Int64 8L), Some AST.TInt64) ->
      Option.is_some stringLength || Option.is_some blobLength
  | _ -> false

let analyze names stringLength blobLength (func : S.functionDef) =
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
        match definition ptr with
        | Some (A.StringToRawPtr receiver) ->
            Option.map
              (fun length -> { receiver = resolve receiver; length })
              stringLength
        | Some (A.BlobToRawPtr receiver) ->
            Option.map
              (fun length -> { receiver = resolve receiver; length })
              blobLength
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
    | Some (A.Prim (((A.Eq | A.Neq) as op), left, right))
      when truth = (op = A.Neq) ->
        let positiveLength value =
          if Option.is_some (extent value) then
            [ { index = zero; limit = value; below = true } ]
          else []
        in
        if resolve left = zero then positiveLength (resolve right)
        else if resolve right = zero then positiveLength (resolve left)
        else []
    | Some (A.Prim (op, left, right)) ->
        Option.to_list
          (Option.map
             (fun rel -> { rel with below = rel.below = truth })
             (comparison op left right))
    | _ -> []
  in
  let offset = function
    | A.Prim (A.Add, base, A.IntLiteral (A.Int64 amount))
    | A.Prim (A.Add, A.IntLiteral (A.Int64 amount), base) ->
        Some (resolve base, amount)
    | _ -> None
  in
  let same a b =
    a = b
    || (match (extent a, extent b) with Some a, Some b -> a = b | _ -> false)
    ||
    match
      (Option.bind (definition a) offset, Option.bind (definition b) offset)
    with
    | Some a, Some b -> a = b
    | _ -> false
  in
  (resolve, definition, extent, parameters, comparison, facts, same)

let optimize names stringLength blobLength listReads version
    (func : S.functionDef) =
  if
    not
      (S.LabelMap.exists
         (fun _ block ->
           List.exists
             (fun (_, expr) -> hasLength names stringLength blobLength expr)
             block.S.operations)
         func.S.blocks)
  then None
  else
    let resolve, definition, extent, parameters, comparison, facts, same =
      analyze names stringLength blobLength func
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
    let positive known value =
      List.exists
        (fun fact ->
          fact.below && same fact.limit value
          &&
          match fact.index with
          | A.IntLiteral (A.Int64 low) -> low >= 0L
          | _ -> false)
        known
    in
    let quotient index =
      match definition index with
      | Some (A.Prim (A.Div, size, A.IntLiteral (A.Int64 divisor)))
        when divisor > 1L ->
          Option.map (fun extent -> (resolve size, extent)) (extent size)
      | _ -> None
    in
    let quotientProof known rel =
      let* size, source = quotient rel.index in
      if rel.limit = zero then Some (not rel.below)
      else if extent rel.limit = Some source && positive known size then
        Some rel.below
      else None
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
                        | None -> (
                            match quotientProof (Lazy.force known) rel with
                            | Some _ as result -> result
                            | None -> prove label rel))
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
    let local, types, localCount =
      let uses = lazy (SSAOptimization.useCounts func) in
      let used id count = M.find_opt id (Lazy.force uses) = Some count in
      let rewrite label block state =
        let blocks, types, count = state in
        let adapted =
          let* condition, yes, no =
            match block.S.terminator with
            | S.Branch (condition, yes, no) when yes <> no ->
                Some (resolve condition, yes, no)
            | _ -> None
          in
          let* tag, case, equal =
            match definition condition with
            | Some
                (A.Prim
                   (((A.Eq | A.Neq) as op), tag, A.IntLiteral (A.Int64 case)))
            | Some
                (A.Prim
                   (((A.Eq | A.Neq) as op), A.IntLiteral (A.Int64 case), tag))
              ->
                Some (resolve tag, case, op = A.Eq)
            | _ -> None
          in
          let* condition, tag, result =
            match (condition, tag, definition tag) with
            | A.Var condition, A.Var tag, Some (A.TupleGet (A.Var result, 0))
              when (case = 0L || case = 1L)
                   && used result 2 && used tag 1 && used condition 1 ->
                Some (condition, tag, result)
            | _ -> None
          in
          let* receiver, index, read, element =
            match List.assoc_opt result block.S.operations with
            | Some (A.Call (target, [ receiver; index ])) ->
                Option.map
                  (fun (read, element) -> (receiver, index, read, element))
                  (F.tryFind target listReads)
            | _ -> None
          in
          let* size, source = quotient index in
          let picked = if equal = (case = 0L) then yes else no in
          let* found = S.LabelMap.find_opt picked blocks in
          if
            source.receiver <> resolve receiver
            || (not (positive (premises label) size))
            || (not (knownEdge picked))
            || found.S.parameters <> []
          then None
          else
            let replaced, operations =
              List.fold_left_map
                (fun replaced (id, expr) ->
                  match expr with
                  | A.TupleGet (A.Var option, 1) when option = result ->
                      (true, (id, A.TypedAtom (A.Var result, element)))
                  | _ -> (replaced, (id, expr)))
                false found.S.operations
            in
            if not replaced then None
            else
              let prefix =
                List.filter_map
                  (fun (id, expr) ->
                    if id = result then
                      Some (id, A.Call (read, [ receiver; index ]))
                    else if id = tag || id = condition then None
                    else Some (id, expr))
                  block.S.operations
              in
              let block =
                {
                  block with
                  S.operations = prefix;
                  terminator = S.Jump (picked, []);
                }
              in
              let found = { found with S.operations } in
              Some
                ( S.LabelMap.add picked found (S.LabelMap.add label block blocks),
                  M.add result element types,
                  count + 1 )
        in
        Option.value ~default:state adapted
      in
      S.LabelMap.fold rewrite local (local, func.S.freshValueTypes, localCount)
    in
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
                    (label, block, id, args) :: calls
                | _ -> calls)
              calls block.S.operations)
          func.S.blocks []
      in
      if recursive = [] then None
      else
        let worker target facts =
          if not (knownEdge target) then None
          else
            let validCall (label, block, call, args) =
              dominates target label
              && List.length args = List.length parameters
              && S.returnsValue func.S.blocks block call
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
              let counterBounds =
                List.filter_map
                  (fun fact ->
                    if
                      fact.below && stableAtom fact.limit
                      && unchanged fact.limit && tracks fact.index
                    then Some (fact.index, fact.limit)
                    else None)
                  facts
              in
              let invariantInput value =
                let value = resolve value in
                stableAtom value && unchanged value
              in
              let invariant value =
                let value = resolve value in
                if invariantInput value then Some (Input value)
                else
                  match definition value with
                  | Some (A.Prim (A.Mul, left, right))
                    when invariantInput left && invariantInput right ->
                      Some (Product (resolve left, resolve right))
                  | _ -> None
              in
              let covered index =
                let counter value limit =
                  Option.map
                    (fun bound -> (value, limit bound))
                    (List.assoc_opt value counterBounds)
                in
                let scaled left right =
                  if invariantInput right then
                    counter (resolve left) (fun limit ->
                        Affine
                          { limit; stride = resolve right; offset = Input zero })
                  else None
                in
                let affine base offset =
                  let* offset = invariant offset in
                  let scaled left right =
                    if invariantInput right then
                      counter (resolve left) (fun limit ->
                          Affine { limit; stride = resolve right; offset })
                    else None
                  in
                  match definition base with
                  | Some (A.Prim (A.Mul, left, right)) -> (
                      match scaled left right with
                      | Some _ as result -> result
                      | None -> scaled right left)
                  | _ ->
                      counter (resolve base) (fun limit ->
                          Affine { limit; stride = int 1L; offset })
                in
                match definition index with
                | Some (A.Prim (A.Mod, base, A.IntLiteral (A.Int64 modulus)))
                  when modulus > 0L ->
                    counter (resolve base) (fun _ -> Count modulus)
                | Some (A.Prim (A.Add, left, right)) -> (
                    let shifted base amount =
                      match resolve amount with
                      | A.IntLiteral (A.Int64 offset) when offset >= 0L ->
                          counter (resolve base) (fun limit ->
                              Before (limit, offset))
                      | _ -> affine base amount
                    in
                    match shifted left right with
                    | Some _ as result -> result
                    | None -> shifted right left)
                | Some (A.Prim (A.Mul, left, right)) -> (
                    match scaled left right with
                    | Some _ as result -> result
                    | None -> scaled right left)
                | _ -> counter index (fun limit -> Before (limit, 0L))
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
                                let* counter, limit = covered rel.index in
                                if
                                  stableAtom extent.receiver
                                  && unchanged extent.receiver
                                  && Option.is_none
                                       (established (premises label) rel)
                                then
                                  Some
                                    {
                                      counter;
                                      access = rel.index;
                                      upper = limit;
                                      extent;
                                    }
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
              (* A short scan with separate counters pays for multiple dynamic
                 entry guards on every invocation. Keep those loops intact so
                 MIR can hoist the stable length reads without a dispatch. *)
              let counters =
                List.map (fun proof -> proof.counter) requirements
                |> List.sort_uniq compare
              in
              match counters with
              | [ counter ]
                when S.LabelMap.cardinal func.S.blocks <= 48
                     || List.exists
                          (fun proof ->
                            match proof.upper with Affine _ -> true | _ -> false)
                          requirements ->
                  let prove label rel =
                    if
                      dominates target label
                      && List.exists
                           (fun proof ->
                             rel.limit = zero
                             && (same proof.access rel.index
                                || proof.counter = rel.index)
                             || same proof.access rel.index
                                && extent rel.limit = Some proof.extent)
                           requirements
                    then
                      Some
                        (if rel.limit = zero then not rel.below else rel.below)
                    else None
                  in
                  let fastBlocks, _ = rewriteBlocks prove in
                  Some
                    ( fastBlocks,
                      counter,
                      List.assoc_opt counter counterBounds,
                      requirements )
              | _ -> None
        in
        List.find_map (fun (target, facts) -> worker target facts) edges
    in
    match
      if version && S.LabelMap.cardinal func.S.blocks <= 96 then attempt ()
      else None
    with
    | None when localCount = 0 -> None
    | None -> Some [ { func with S.blocks = local; freshValueTypes = types } ]
    | Some (fastBlocks, counter, limit, requirements) ->
        let fastName = func.S.name ^ "__index_in_bounds" in
        let slowName = func.S.name ^ "__index_checked" in
        let fast = AST.generatedFunctionId fastName
        and slow = AST.generatedFunctionId slowName in
        let rehome target name blocks freshValueTypes =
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
          { func with S.id = target; name; blocks; freshValueTypes }
        in
        let initial = (S.freshValueGenerator func, func.S.freshValueTypes) in
        let add expression typ (operations, state) =
          let ((id, _) as operation), state =
            SSAListBounds.bind expression typ state
          in
          (A.Var id, (operation :: operations, state))
        in
        let finish expression (operations, state) =
          let ((test, _) as guard), state =
            SSAListBounds.bind expression AST.TBool state
          in
          (state, (List.rev (guard :: operations), test))
        in
        let state, lower =
          finish (A.Prim (A.Gte, counter, zero)) ([], initial)
        in
        let state, upper =
          List.fold_left_map
            (fun state proof ->
              let field, setup =
                if Some proof.extent.length = stringLength then
                  let pointer, setup =
                    add (A.StringToRawPtr proof.extent.receiver)
                      AST.TInternalRawPtr ([], state)
                  in
                  (A.RawGet (pointer, int 8L, Some AST.TInt64), setup)
                else if Some proof.extent.length = blobLength then
                  let pointer, setup =
                    add (A.BlobToRawPtr proof.extent.receiver)
                      AST.TInternalRawPtr ([], state)
                  in
                  (A.RawGet (pointer, int 8L, Some AST.TInt64), setup)
                else
                  ( A.Call (proof.extent.length, [ proof.extent.receiver ]),
                    ([], state) )
              in
              let size, setup = add field AST.TInt64 setup in
              match proof.upper with
              | Count count ->
                  let state, guard =
                    finish (A.Prim (A.Gte, size, int count)) setup
                  in
                  (state, [ guard ])
              | Before (limit, 0L) ->
                  let state, guard =
                    finish (A.Prim (A.Lte, limit, size)) setup
                  in
                  (state, [ guard ])
              | Before (limit, offset) ->
                  (* Both operands are nonnegative. Subtracting before the
                     comparison avoids evaluating an overflowing index. *)
                  let room, setup =
                    add (A.Prim (A.Sub, size, int offset)) AST.TInt64 setup
                  in
                  let state, guard =
                    finish (A.Prim (A.Lte, limit, room)) setup
                  in
                  (state, [ guard ])
              | Affine { limit; stride; offset } ->
                  let offset, setup =
                    match offset with
                    | Input value -> (value, setup)
                    | Product (left, right) ->
                        add (A.Prim (A.Mul, left, right)) AST.TInt64 setup
                  in
                  let check op left right setup =
                    add (A.Prim (op, left, right)) AST.TBool setup
                  in
                  let positive, setup = check A.Gt stride zero setup in
                  let nonnegative, setup = check A.Gte offset zero setup in
                  let inRange, setup = check A.Lt offset size setup in
                  let valid, setup = check A.And positive nonnegative setup in
                  let state, precondition =
                    finish (A.Prim (A.And, valid, inRange)) setup
                  in
                  (* With a positive stride and an in-bounds offset, this
                     division checks the last iteration without evaluating an
                     overflowing multiply or addition. A nonpositive limit
                     reaches no iterations, since the entry counter is >= 0. *)
                  let room, setup =
                    add (A.Prim (A.Sub, size, offset)) AST.TInt64 ([], state)
                  in
                  let room, setup =
                    add (A.Prim (A.Sub, room, int 1L)) AST.TInt64 setup
                  in
                  let maxCounter, setup =
                    add (A.Prim (A.Div, room, stride)) AST.TInt64 setup
                  in
                  let bound, setup =
                    add (A.Prim (A.Add, maxCounter, int 1L)) AST.TInt64 setup
                  in
                  let state, covered =
                    finish (A.Prim (A.Lte, limit, bound)) setup
                  in
                  (state, [ precondition; covered ]))
            state requirements
        in
        let upper = List.concat upper in
        let fastWorker =
          rehome fast fastName fastBlocks func.S.freshValueTypes
        in
        let period =
          List.filter_map
            (fun proof ->
              match proof.upper with
              | Count n
                when n > 1L && n <= 4095L && Int64.logand n (Int64.pred n) <> 0L
                ->
                  Some n
              | _ -> None)
            requirements
          |> List.sort_uniq Int64.compare
        in
        let forwardIteration args =
          match counter with
          | A.Var induction ->
              let params = List.map (fun p -> p.A.id) func.S.typedParams in
              let actuals = List.combine params args in
              Option.exists
                (fun next ->
                  match definition next with
                  | Some (A.Prim (A.Add, left, right)) ->
                      (resolve left = counter && resolve right = int 1L)
                      || (resolve right = counter && resolve left = int 1L)
                  | _ -> false)
                (List.assoc_opt induction actuals)
          | _ -> false
        in
        let modulo n = function
          | A.Prim (A.Mod, base, modulus) ->
              resolve base = counter && modulus = int n
          | _ -> false
        in
        let matchingRead n = function
          | A.Call (target, [ receiver; index ])
          | A.BorrowedCall (target, [ receiver; index ]) ->
              let* op = definition index in
              if
                (not (modulo n op))
                || not
                     (Seq.exists
                        (fun (read, element) ->
                          target = read && element = AST.TInt64)
                        (F.values listReads))
              then None
              else
                let* proof =
                  List.find_opt
                    (fun proof ->
                      proof.upper = Count n
                      && proof.extent.receiver = resolve receiver
                      && same proof.access index)
                    requirements
                in
                Some (target, proof.extent.receiver)
          | _ -> None
        in
        let cached =
          let* n = match period with [ n ] -> Some n | _ -> None in
          let* limit = limit in
          let recursionsAdvance =
            S.LabelMap.for_all
              (fun _ block ->
                List.for_all
                  (function
                    | _, A.Call (call, args) when call = fast ->
                        forwardIteration args
                    | _ -> true)
                  block.S.operations)
              fastWorker.S.blocks
          in
          let reads =
            S.LabelMap.fold
              (fun _ block reads ->
                List.filter_map
                  (fun (_, operation) -> matchingRead n operation)
                  block.S.operations
                @ reads)
              fastWorker.S.blocks []
            |> List.sort_uniq compare
          in
          match reads with
          | [ (read, receiver) ] when recursionsAdvance ->
              Some (n, limit, read, receiver)
          | _ -> None
        in
        let makeCache n limit read receiver =
          (* The checked worker already proves that the entire prefix exists.
             Cache its scalar words once when the loop spans several periods. *)
          let name = fastName ^ "_cached" in
          let id = AST.generatedFunctionId name in
          let dispatchName = fastName ^ "_cycle" in
          let dispatchId = AST.generatedFunctionId dispatchName in
          let bind typ expression state =
            let ((id, _) as operation), state =
              SSAListBounds.bind expression typ state
            in
            (A.Var id, operation, state)
          in
          let parameter typ (gen, types) =
            let id, gen = A.freshVar gen in
            ({ A.id; typ }, (gen, M.add id typ types))
          in
          let slot, workerState =
            parameter AST.TInt64
              (S.freshValueGenerator fastWorker, fastWorker.S.freshValueTypes)
          in
          let buffer, workerState = parameter AST.TInternalRawPtr workerState in
          let slotValue = A.Var slot.A.id and raw = A.Var buffer.A.id in
          let blocks, (_, types) =
            S.LabelMap.fold
              (fun label block (blocks, state) ->
                let state, operations =
                  List.fold_left_map
                    (fun state ((result, operation) as binding) ->
                      if modulo n operation then
                        (state, [ (result, A.Atom slotValue) ])
                      else if Option.is_some (matchingRead n operation) then
                        let offset, scale, state =
                          bind AST.TInt64
                            (A.Prim (A.Mul, slotValue, int 8L))
                            state
                        in
                        ( state,
                          [
                            scale;
                            (result, A.RawGet (raw, offset, Some AST.TInt64));
                          ] )
                      else
                        match operation with
                        | A.Call (call, args) when call = fast ->
                            let incremented, advance, state =
                              bind AST.TInt64
                                (A.Prim (A.Add, slotValue, int 1L))
                                state
                            in
                            let wrap, check, state =
                              bind AST.TBool
                                (A.Prim (A.Eq, incremented, int n))
                                state
                            in
                            let next, select, state =
                              bind AST.TInt64
                                (A.IfValue (wrap, zero, incremented))
                                state
                            in
                            ( state,
                              [
                                advance;
                                check;
                                select;
                                (result, A.Call (id, args @ [ next; raw ]));
                              ] )
                        | _ -> (state, [ binding ]))
                    state block.S.operations
                in
                ( S.LabelMap.add label
                    { block with S.operations = List.concat operations }
                    blocks,
                  state ))
              fastWorker.S.blocks
              (S.LabelMap.empty, workerState)
          in
          let worker =
            {
              fastWorker with
              S.id;
              name;
              blocks;
              freshValueTypes = types;
              typedParams = fastWorker.S.typedParams @ [ slot; buffer ];
            }
          in
          let args = List.map (fun p -> A.Var p.A.id) func.S.typedParams in
          let state = (S.freshValueGenerator func, func.S.freshValueTypes) in
          let threshold = int (Int64.mul 4L n) in
          let room, checkLimit, state =
            bind AST.TBool (A.Prim (A.Gte, limit, threshold)) state
          in
          let latestStart, subtract, state =
            bind AST.TInt64 (A.Prim (A.Sub, limit, threshold)) state
          in
          let useCache, checkCounter, state =
            bind AST.TBool (A.Prim (A.Lte, counter, latestStart)) state
          in
          let bytes = int (Int64.mul 8L n) in
          let cache, alloc, state =
            bind AST.TInternalRawPtr (A.RawAlloc bytes) state
          in
          let index, state = parameter AST.TInt64 state in
          let i = A.Var index.A.id in
          let more, checkFill, state =
            bind AST.TBool (A.Prim (A.Lt, i, int n)) state
          in
          let value, load, state =
            bind AST.TInt64 (A.Call (read, [ receiver; i ])) state
          in
          let offset, scale, state =
            bind AST.TInt64 (A.Prim (A.Mul, i, int 8L)) state
          in
          let _, store, state =
            bind AST.TUnit (A.RawWriteWord (cache, offset, value)) state
          in
          let nextIndex, advance, state =
            bind AST.TInt64 (A.Prim (A.Add, i, int 1L)) state
          in
          let phase, initSlot, state =
            bind AST.TInt64 (A.Prim (A.Mod, counter, int n)) state
          in
          let value, call, state =
            bind func.S.returnType (A.Call (id, args @ [ phase; cache ])) state
          in
          let _, release, state =
            bind AST.TUnit (A.RawFreeSized (cache, bytes)) state
          in
          let ordinary, fallbackCall, (_, types) =
            bind func.S.returnType (A.Call (fast, args)) state
          in
          let entry = S.Label 0
          and start = S.Label 1
          and allocate = S.Label 2
          and header = S.Label 3
          and fill = S.Label 4
          and done_ = S.Label 5
          and fallback = S.Label 6 in
          let block label parameters operations terminator =
            (label, { S.label; parameters; operations; terminator })
          in
          let dispatch =
            {
              func with
              S.id = dispatchId;
              name = dispatchName;
              entry;
              freshValueTypes = types;
              blocks =
                S.LabelMap.of_list
                  [
                    block entry [] [ checkLimit ]
                      (S.Branch (room, start, fallback));
                    block start [] [ subtract; checkCounter ]
                      (S.Branch (useCache, allocate, fallback));
                    block allocate [] [ alloc ] (S.Jump (header, [ zero ]));
                    block header [ index ] [ checkFill ]
                      (S.Branch (more, fill, done_));
                    block fill []
                      [ load; scale; store; advance ]
                      (S.Jump (header, [ nextIndex ]));
                    block done_ [] [ initSlot; call; release ] (S.Return value);
                    block fallback [] [ fallbackCall ] (S.Return ordinary);
                  ];
            }
          in
          (dispatchId, [ dispatch; worker ])
        in
        (* A shallow vector consists of one flat table of leaf pointers.
           Pass that table and slice base across the recursive worker. The
           bounds guards already prove every access to the borrowed storage. *)
        let shallowAccess () =
          let* limit = limit in
          let receivers =
            List.filter_map
              (fun proof ->
                let receiver = proof.extent.receiver in
                match receiver with
                | A.Var id ->
                    if List.assoc_opt id parameters = Some (AST.TList AST.TInt64)
                    then Some receiver else None
                | _ -> None)
              requirements
            |> List.sort_uniq Stdlib.compare
          in
          let strided =
            List.exists
              (fun proof ->
                match proof.upper with
                | Affine { stride; _ } -> stride <> int 1L
                | _ -> false)
              requirements
          in
          if List.length receivers < 2 || not strided then None
          else
            let dispatchName = fastName ^ "_vector_dispatch" in
            let workerName = fastName ^ "_vector" in
            let dispatchId = AST.generatedFunctionId dispatchName in
            let workerId = AST.generatedFunctionId workerName in
            let parameter typ (gen, types) =
              let id, gen = A.freshVar gen in
              ({ A.id; typ }, (gen, M.add id typ types))
            in
            let state, views =
              List.fold_left_map
                (fun state receiver ->
                  let start, state = parameter AST.TInt64 state in
                  let tree, state = parameter AST.TInternalRawPtr state in
                  (state, (receiver, (start, tree))))
                (S.freshValueGenerator fastWorker, fastWorker.S.freshValueTypes)
                receivers
            in
            let viewParameters =
              List.concat_map (fun (_, (start, tree)) -> [ start; tree ]) views
            in
            let viewArguments = List.map (fun p -> A.Var p.A.id) viewParameters in
            let scalarRead = function
              | A.Call (id, [ receiver; index ])
              | A.BorrowedCall (id, [ receiver; index ])
                when Seq.exists
                       (fun (read, element) -> id = read && element = AST.TInt64)
                       (F.values listReads) ->
                  Option.map
                    (fun (start, tree) -> (start, tree, index))
                    (List.assoc_opt (resolve receiver) views)
              | _ -> None
            in
            let blocks, (_, types) =
              S.LabelMap.fold
                (fun label block (blocks, state) ->
                  let operations, state =
                    List.fold_left
                      (fun (ops, state) ((result, operation) as binding) ->
                        match scalarRead operation with
                        | Some (start, tree, index) ->
                            let prim op a b setup =
                              add (A.Prim (op, a, b)) AST.TInt64 setup
                            in
                            let slot, setup =
                              prim A.Add (A.Var start.A.id) index ([], state)
                            in
                            let offset index setup =
                              let bytes, setup = prim A.Shl index (int 3L) setup in
                              prim A.Add bytes (int 8L) setup
                            in
                            let child, setup = prim A.Shr slot (int 5L) setup in
                            let child, setup = offset child setup in
                            let leaf, setup =
                              add (A.RawGet (A.Var tree.A.id, child, Some AST.TInt64))
                                AST.TInt64 setup
                            in
                            let leaf, setup =
                              add (A.ListToRawPtr leaf) AST.TInternalRawPtr setup
                            in
                            let lane, setup = prim A.BitAnd slot (int 31L) setup in
                            let lane, (loads, state) = offset lane setup in
                            let read = (result, A.RawGet (leaf, lane, Some AST.TInt64)) in
                            (read :: loads @ ops, state)
                        | None -> (
                            match operation with
                            | A.Call (callee, args) when callee = fast ->
                                ((result, A.Call (workerId, args @ viewArguments)) :: ops, state)
                            | _ -> (binding :: ops, state)))
                      ([], state) block.S.operations
                  in
                  ( S.LabelMap.add label
                      { block with S.operations = List.rev operations } blocks,
                    state ))
                fastWorker.S.blocks (S.LabelMap.empty, state)
            in
            let worker =
              {
                fastWorker with
                S.id = workerId;
                name = workerName;
                blocks;
                freshValueTypes = types;
                typedParams = fastWorker.S.typedParams @ viewParameters;
              }
            in
            let state, sizeCheck =
              finish (A.Prim (A.Gte, limit, int 8L))
                ([], (S.freshValueGenerator func, func.S.freshValueTypes))
            in
            let state, inputs =
              List.fold_left_map
                (fun state receiver ->
                  let tag, setup =
                    add (A.Prim (A.BitAnd, receiver, int 7L)) AST.TInt64
                      ([], state)
                  in
                  let state, isVector = finish (A.Prim (A.Eq, tag, int 4L)) setup in
                  let root, setup = add (A.ListToRawPtr receiver) AST.TInternalRawPtr ([], state) in
                  let read n setup =
                    add (A.RawGet (root, int n, Some AST.TInt64)) AST.TInt64 setup
                  in
                  let shift, setup = read 24L setup in
                  let start, setup = read 0L setup in
                  let node, setup = read 16L setup in
                  let tree, setup = add (A.ListToRawPtr node) AST.TInternalRawPtr setup in
                  let state, shallow = finish (A.Prim (A.Eq, shift, int 5L)) setup in
                  (state, ([ isVector; shallow ], [ start; tree ])))
                state receivers
            in
            let guards = sizeCheck :: List.concat_map fst inputs in
            let arguments = List.concat_map snd inputs in
            let dispatch =
              { (SSAListBounds.guardedEntry func workerId fast arguments guards state)
                with S.id = dispatchId; name = dispatchName }
            in
            Some (dispatchId, [ dispatch; worker ])
        in
        let entry, extra =
          match cached with
          | Some (n, limit, read, receiver) -> makeCache n limit read receiver
          | None -> Option.value ~default:(fast, []) (shallowAccess ())
        in
        Some
          ([
             SSAListBounds.guardedEntry func entry slow [] (lower :: upper)
               state;
             fastWorker;
             rehome slow slowName local types;
           ]
          @ extra)

(* A direct match needs neither an Option allocation nor an owned payload.
   Preserve both continuations and read the integer before anything in
   the Some arm can change the list. A second incoming edge could bypass
   the bounds check. *)
let unboxReads length listReads (func : S.functionDef) =
  let module B = S.LabelMap in
  let uses = lazy (SSAOptimization.useCounts func) in
  let incoming = lazy (SSAOptimization.predecessorCounts func) in
  let used id count = M.find_opt id (Lazy.force uses) = Some count in
  let replace blocks fresh block branch yes no =
    match List.rev block.S.operations with
    | ( condition,
        A.Prim
          (((A.Eq | A.Neq) as op), A.Var tested, A.IntLiteral (A.Int64 case)) )
      :: (tag, A.TupleGet (A.Var option, 0))
      :: (result, A.Call (lookup, [ A.Var source; index ]))
      :: prefix
      when condition = branch && tested = tag && option = result
           && (case = 0L || case = 1L) -> (
        let* read, element = F.tryFind lookup listReads in
        let found, missing =
          if op = A.Eq = (case = 0L) then (yes, no) else (no, yes)
        in
        let* success = B.find_opt found blocks in
        match (success.S.parameters, success.S.operations) with
        | [], (payload, A.TupleGet (A.Var value, 1)) :: rest
          when value = result && element = AST.TInt64
               && M.find_opt source func.S.freshValueTypes
                  = Some (AST.TList element)
               && M.find_opt payload func.S.freshValueTypes = Some element
               && used result 2 && used tag 1 && used condition 1
               && found <> func.S.entry && found <> block.S.label
               && B.find_opt found (Lazy.force incoming) = Some 1 ->
            let bind = SSAListBounds.bind in
            let ((size, _) as len), state =
              bind
                (A.Call (length, [ A.Var source ]))
                AST.TInt64 (Lazy.force fresh)
            in
            let ((lo, _) as lower), state =
              bind (A.Prim (A.Gte, index, zero)) AST.TBool state
            in
            let ((hi, _) as upper), (gen, types) =
              bind (A.Prim (A.Lt, index, A.Var size)) AST.TBool state
            in
            let guard = (branch, A.Prim (A.And, A.Var lo, A.Var hi)) in
            let operations =
              List.rev_append prefix [ len; lower; upper; guard ]
            in
            let block =
              {
                block with
                S.operations;
                terminator = S.Branch (A.Var branch, found, missing);
              }
            in
            let load = (payload, A.Call (read, [ A.Var source; index ])) in
            let success = { success with S.operations = load :: rest } in
            let blocks =
              B.add found success (B.add block.S.label block blocks)
            in
            Some (blocks, lazy (gen, M.remove result (M.remove tag types)))
        | _ -> None)
    | _ -> None
  in
  let rewrite label original ((blocks, fresh) as state) =
    match original.S.terminator with
    | S.Branch (A.Var branch, yes, no) when yes <> no ->
        (* A previous match can have changed the first operation here. *)
        let block =
          match B.find_opt label blocks with
          | Some b -> b
          | None -> Crash.crash "Missing list lookup block"
        in
        Option.value ~default:state (replace blocks fresh block branch yes no)
    | _ -> state
  in
  let initial = lazy (S.freshValueGenerator func, func.S.freshValueTypes) in
  let blocks, fresh = B.fold rewrite func.S.blocks (func.S.blocks, initial) in
  if blocks == func.S.blocks then func
  else { func with S.blocks; freshValueTypes = snd (Lazy.force fresh) }

let apply (context : ANFConstants.optimizeContext) options ~functionRegistry
    ~version functions =
  let ids = context.ANFConstants.functionIds in
  (* Only the unsuffixed function and its underscore specializations belong
     to a family. A longer name with the same stem can be unrelated. *)
  let foldFamily prefix step init =
    let init =
      match StringOrder.Map.find_opt prefix ids with
      | None -> init
      | Some id -> step prefix id init
    in
    StringOrder.foldPrefix (prefix ^ "_") step ids init
  in
  let stringLength =
    StringOrder.Map.find_opt "Darklang.Stdlib.String.__byteLength" ids
  in
  let blobLength =
    StringOrder.Map.find_opt "Darklang.Stdlib.__Bytes.__byteLength" ids
  in
  let names =
    let add _ id names = F.add id () names in
    List.fold_left
      (fun names id -> F.add id () names)
      F.empty
      (List.filter_map Fun.id [ stringLength; blobLength ])
    |> foldFamily "Darklang.Stdlib.List.__length" add
    |> foldFamily "Darklang.Stdlib.List.length" add
  in
  let addReads prefix reads =
    foldFamily prefix
      (fun name id reads ->
        let lookup =
          let suffix =
            String.sub name (String.length prefix)
              (String.length name - String.length prefix)
          in
          let* read =
            StringOrder.Map.find_opt
              ("Darklang.Stdlib.List.__digitsGetAt" ^ suffix)
              ids
          in
          match
            (F.tryFind id functionRegistry, F.tryFind read functionRegistry)
          with
          | ( Some
                ( _,
                  AST.TFunction
                    ( [ AST.TList element; AST.TInt64 ],
                      AST.TSum ("Darklang.Stdlib.Option.Option", [ payload ]) )
                ),
              Some (_, AST.TFunction ([ AST.TList input; AST.TInt64 ], output))
            )
            when element = payload && element = input && element = output
                 && EscapeAnalysisFacts.isScalarType element
                 && not (LoweringPrimitives.canUseNullaryZeroForPayload element)
            ->
              Some (read, element)
          | _ -> None
        in
        match lookup with Some read -> F.add id read reads | None -> reads)
      reads
  in
  let listReads =
    F.empty
    |> addReads "Builtin.listGetAt"
    |> addReads "Darklang.Stdlib.List.getAt"
  in
  let discardUnusedLengths (func : S.functionDef) =
    let used = SSAOptimization.useCounts func in
    let blocks =
      S.LabelMap.map
        (fun block ->
          let operations =
            List.filter
              (function
                | id, (A.Call (length, [ _ ]) | A.BorrowedCall (length, [ _ ]))
                  when F.containsKey length names ->
                    M.mem id used
                | _ -> true)
              block.S.operations
          in
          { block with S.operations })
        func.S.blocks
    in
    { func with S.blocks }
  in
  let unbox =
    match
      StringOrder.Map.find_opt "Darklang.Stdlib.List.__length_i64"
        context.ANFConstants.functionIds
    with
    | Some length
      when F.tryFind length functionRegistry
           = Some
               ( "Darklang.Stdlib.List.__length_i64",
                 AST.TFunction ([ AST.TList AST.TInt64 ], AST.TInt64) ) ->
        unboxReads length listReads
    | _ -> Fun.id
  in
  let optimize = optimize names stringLength blobLength listReads version in
  let finish functions =
    (* Once folding removes a check, its typed extent call has no effects
       to preserve. Keep the general rule for arbitrary SSA calls. *)
    SSAOptimization.optimizeFunctions context options functions
    |> List.map (fun f -> unbox (discardUnusedLengths f))
  in
  List.concat_map
    (fun func ->
      match optimize func with
      | Some functions -> finish functions
      | None -> (
          let exposed = unbox func in
          (* An immediate getAt match can introduce the first explicit
             length comparison in this loop. Give those checked accesses
             the same bounds proofs as an inlined lookup. *)
          if (not version) || exposed == func then [ exposed ]
          else
            match optimize exposed with
            | Some functions -> finish functions
            | None -> [ exposed ]))
    functions
