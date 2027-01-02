(* SSAListPartition.ml - Combine three pure scalar comparison filters into a stable partition. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap

let ( let* ) = Option.bind
let word n = A.IntLiteral (A.Int64 n)
let var id = A.Var id
let listType = AST.TList AST.TInt64

let rec resolve operations = function
  | A.Var id as value -> (
      match M.find_opt id operations with
      | Some (A.Atom alias | A.TypedAtom (alias, _)) -> resolve operations alias
      | _ -> value)
  | value -> value

let comparison (func : S.functionDef) =
  match func.S.typedParams with
  | [ env; value ]
    when value.A.typ = AST.TInt64 && S.LabelMap.cardinal func.S.blocks = 1 -> (
      let* block = S.LabelMap.find_opt func.S.entry func.S.blocks in
      let definitions =
        List.fold_left
          (fun defs (id, op) -> M.add id op defs)
          M.empty block.S.operations
      in
      let isPivot atom =
        match resolve definitions atom with
        | A.Var id ->
            M.find_opt id definitions = Some (A.TupleGet (var env.A.id, 1))
        | _ -> false
      in
      let* result =
        match block.S.terminator with
        | S.Return value -> (
            match resolve definitions value with
            | A.Var id -> Some id
            | _ -> None)
        | _ -> None
      in
      let pure =
        List.for_all
          (function
            | _, (A.Atom _ | A.TypedAtom _) -> true
            | _, A.TupleGet (source, 1) -> source = var env.A.id
            | id, A.Prim _ -> id = result
            | _ -> false)
          block.S.operations
      in
      if not pure then None
      else
        match M.find_opt result definitions with
        | Some (A.Prim (op, left, right))
          when resolve definitions left = var value.A.id && isPivot right -> (
            match op with
            | A.Lt -> Some 0
            | A.Eq -> Some 1
            | A.Gt -> Some 2
            | _ -> None)
        | Some (A.Prim (op, left, right))
          when isPivot left && resolve definitions right = var value.A.id -> (
            match op with
            | A.Gt -> Some 0
            | A.Eq -> Some 1
            | A.Lt -> Some 2
            | _ -> None)
        | _ -> None)
  | _ -> None

let name = "__dark_list_partition_i64"
let returnType = AST.TTuple [ listType; listType; listType ]

let bind typ op state =
  let ((id, _) as binding), state = SSAListBounds.bind op typ state in
  (var id, binding, state)

let param typ (gen, types) =
  let id, gen = A.freshVar gen in
  ({ A.id; typ }, (gen, M.add id typ types))

let parameters () =
  let source, state = param listType (A.VarGen 4000, M.empty) in
  let pivot, state = param AST.TInt64 state in
  (source, pivot, state)

(* Retain the list-only worker when the buffer helpers aren't available. *)
let build head tail push reverse =
  let source, pivot, state = parameters () in
  let input, state = param listType state in
  let lower, state = param listType state in
  let equal, state = param listType state in
  let higher, state = param listType state in
  let get p = var p.A.id in
  let empty, check, state =
    bind AST.TBool (A.Prim (A.Eq, get input, word 0L)) state
  in
  let item, read, state =
    bind AST.TInt64 (A.BorrowedCall (head, [ get input ])) state
  in
  let rest, advance, state =
    bind listType (A.Call (tail, [ get input ])) state
  in
  let isLower, less, state =
    bind AST.TBool (A.Prim (A.Lt, item, get pivot)) state
  in
  let isEqual, equals, state =
    bind AST.TBool (A.Prim (A.Eq, item, get pivot)) state
  in
  let entry = S.Label 0
  and loop = S.Label 1
  and body = S.Label 2
  and compareEqual = S.Label 3
  and finish = S.Label 7 in
  let block label parameters operations terminator =
    (label, { S.label; parameters; operations; terminator })
  in
  let outputLists = [ lower; equal; higher ] in
  let state, append =
    List.fold_left_map
      (fun state (position, output) ->
        let value, prepend, state =
          bind listType (A.Call (push, [ get output; item ])) state
        in
        let results =
          List.mapi
            (fun n old -> if n = position then value else get old)
            outputLists
        in
        ( state,
          block
            (S.Label (4 + position))
            [] [ prepend ]
            (S.Jump (loop, rest :: results)) ))
      state
      (List.mapi (fun n output -> (n, output)) outputLists)
  in
  let state, reversed =
    List.fold_left_map
      (fun state output ->
        let result, operation, state =
          bind listType (A.Call (reverse, [ get output ])) state
        in
        (state, (result, operation)))
      state outputLists
  in
  let result, pack, (_, types) =
    bind returnType (A.TupleAlloc (List.map fst reversed)) state
  in
  {
    S.id = AST.generatedFunctionId name;
    name;
    typedParams = [ source; pivot ];
    returnType;
    returnOwnership = A.OwnedReturn;
    entry;
    blocks =
      S.LabelMap.of_list
        ([
           block entry [] []
             (S.Jump (loop, [ get source; word 0L; word 0L; word 0L ]));
           block loop (input :: outputLists) [ check ]
             (S.Branch (empty, finish, body));
           block body [] [ read; advance; less ]
             (S.Branch (isLower, S.Label 4, compareEqual));
           block compareEqual [] [ equals ]
             (S.Branch (isEqual, S.Label 5, S.Label 6));
           block finish [] (List.map snd reversed @ [ pack ]) (S.Return result);
         ]
        @ append);
    freshValueTypes = types;
    entryRetained = [];
  }

(* Stream all three groups in encounter order, avoiding intermediate
   reversed lists even for inputs that fit in a single vector leaf. *)
let buffered length owned finish =
  let items, bound, state = parameters () in
  let source = var items.A.id and pivot = var bound.A.id in
  let index, state = param AST.TInt64 state in
  let lower, state = param AST.TInt64 state in
  let equal, state = param AST.TInt64 state in
  let higher, state = param AST.TInt64 state in
  let counters = [ lower; equal; higher ] in
  let size, count, state =
    bind AST.TInt64 (A.Call (length, [ source ])) state
  in
  let nonempty, checkSize, state =
    bind AST.TBool (A.Prim (A.Gt, size, word 0L)) state
  in
  let bytes, scale, state =
    bind AST.TInt64 (A.Prim (A.Mul, size, word 8L)) state
  in
  let input, copy, state =
    bind AST.TInternalRawPtr (A.Call (owned, [ source; size ])) state
  in
  (* The lower count never exceeds the read index. After loading a word
     its slot is safe to overwrite in this private Int64 copy. Each finish
     consumes one buffer and frees it at the original allocation size. *)
  let alloc = bind AST.TInternalRawPtr (A.RawAlloc bytes) in
  let same, allocSame, state = alloc state in
  let above, allocAbove, state = alloc state in
  let outputs = [ (lower, input); (equal, same); (higher, above) ] in
  let slot = var index.A.id in
  let more, check, state = bind AST.TBool (A.Prim (A.Lt, slot, bytes)) state in
  let value, load, state =
    bind AST.TInt64 (A.RawGet (input, slot, Some AST.TInt64)) state
  in
  let next, advance, state =
    bind AST.TInt64 (A.Prim (A.Add, slot, word 8L)) state
  in
  let isLower, less, state =
    bind AST.TBool (A.Prim (A.Lt, value, pivot)) state
  in
  let isEqual, equals, state =
    bind AST.TBool (A.Prim (A.Eq, value, pivot)) state
  in
  let entry = S.Label 0
  and init = S.Label 1
  and loop = S.Label 2
  and body = S.Label 3
  and compareEqual = S.Label 4
  and done_ = S.Label 8
  and empty = S.Label 9 in
  let block label parameters operations terminator =
    (label, { S.label; parameters; operations; terminator })
  in
  let state, append =
    List.fold_left_map
      (fun state (position, ((counter : A.typedParam), ptr)) ->
        let offset = var counter.A.id in
        let _, store, state =
          bind AST.TUnit (A.RawWriteWord (ptr, offset, value)) state
        in
        let newer, grow, state =
          bind AST.TInt64 (A.Prim (A.Add, offset, word 8L)) state
        in
        let offsets =
          List.mapi
            (fun n p -> if n = position then newer else var p.A.id)
            counters
        in
        ( state,
          block
            (S.Label (5 + position))
            [] [ store; grow ]
            (S.Jump (loop, next :: offsets)) ))
      state
      (List.mapi (fun n item -> (n, item)) outputs)
  in
  let state, results =
    List.fold_left_map
      (fun state ((counter : A.typedParam), ptr) ->
        let result, convert, state =
          bind listType (A.Call (finish, [ ptr; size; var counter.A.id ])) state
        in
        (state, (result, convert)))
      state outputs
  in
  let ret, pack, state =
    bind returnType (A.TupleAlloc (List.map fst results)) state
  in
  let none, packEmpty, (_, types) =
    bind returnType (A.TupleAlloc [ source; source; source ]) state
  in
  {
    typedParams = [ items; bound ];
    returnType;
    returnOwnership = A.OwnedReturn;
    entryRetained = [];
    S.id = AST.generatedFunctionId name;
    name;
    entry;
    freshValueTypes = types;
    blocks =
      S.LabelMap.of_list
        ([
           block entry [] [ count; checkSize ]
             (S.Branch (nonempty, init, empty));
           block init []
             [ scale; copy; allocSame; allocAbove ]
             (S.Jump (loop, [ word 0L; word 0L; word 0L; word 0L ]));
           block loop (index :: counters) [ check ]
             (S.Branch (more, body, done_));
           block body [] [ load; advance; less ]
             (S.Branch (isLower, S.Label 5, compareEqual));
           block compareEqual [] [ equals ]
             (S.Branch (isEqual, S.Label 6, S.Label 7));
           block empty [] [ packEmpty ] (S.Return none);
           block done_ [] (List.map snd results @ [ pack ]) (S.Return ret);
         ]
        @ append);
  }

type filter = {
  result : A.tempId;
  closure : A.tempId;
  input : A.atom;
  pivot : A.atom;
  position : int;
}

let rewrite filterIds comparisons worker (func : S.functionDef) =
  let eligible =
    S.LabelMap.exists
      (fun _ block ->
        List.exists
          (function
            | _, A.Call (target, _) ->
                FunctionIdMap.containsKey target filterIds
            | _ -> false)
          block.S.operations)
      func.S.blocks
  in
  if not eligible then (false, func)
  else
    let uses = lazy (SSAOptimization.useCounts func) in
    let go label block (blocks, (used, state)) =
      let rec scan operations group edits state used = function
        | [] -> (edits, state, used)
        | (id, op) :: rest -> (
            let candidate =
              match op with
              | A.Call (target, [ input; A.Var closure ])
                when FunctionIdMap.containsKey target filterIds ->
                  let* target, pivot =
                    match M.find_opt closure operations with
                    | Some (A.ClosureAlloc (target, [ pivot ])) ->
                        Some (target, pivot)
                    | _ -> None
                  in
                  let* position = FunctionIdMap.tryFind target comparisons in
                  Some
                    {
                      result = id;
                      closure;
                      input = resolve operations input;
                      pivot = resolve operations pivot;
                      position;
                    }
              | _ -> None
            in
            let operations = M.add id op operations in
            match candidate with
            | Some filter -> (
                let compatible earlier =
                  earlier.input = filter.input
                  && earlier.pivot = filter.pivot
                  && earlier.position <> filter.position
                in
                let group =
                  if List.for_all compatible group then filter :: group
                  else [ filter ]
                in
                match List.rev group with
                | [ first; second; third ] ->
                    let ((tuple, _) as call), state =
                      SSAListBounds.bind
                        (A.Call (worker.S.id, [ first.input; first.pivot ]))
                        worker.S.returnType state
                    in
                    let project filter =
                      (filter.result, A.TupleGet (var tuple, filter.position))
                    in
                    let edits =
                      List.fold_left
                        (fun edits filter ->
                          if
                            M.find_opt filter.closure (Lazy.force uses) = Some 1
                          then M.add filter.closure [] edits
                          else edits)
                        edits group
                    in
                    let edits =
                      edits
                      |> M.add first.result [ call; project first ]
                      |> M.add second.result [ project second ]
                      |> M.add third.result [ project third ]
                    in
                    scan operations [] edits state true rest
                | _ -> scan operations group edits state used rest)
            | None ->
                let group =
                  match op with
                  | A.Atom _ | A.TypedAtom _ | A.ClosureAlloc _ -> group
                  | _ -> []
                in
                scan operations group edits state used rest)
      in
      let edits, (gen, types), used =
        scan M.empty [] M.empty state used block.S.operations
      in
      let operations =
        List.concat_map
          (fun ((id, _) as original) ->
            Option.value (M.find_opt id edits) ~default:[ original ])
          block.S.operations
      in
      let types =
        M.fold
          (fun id replacements types ->
            if replacements = [] then M.remove id types else types)
          edits types
      in
      ( S.LabelMap.add label { block with S.operations } blocks,
        (used, (gen, types)) )
    in
    let blocks, (used, (_, types)) =
      S.LabelMap.fold go func.S.blocks
        ( S.LabelMap.empty,
          (false, (S.freshValueGenerator func, func.S.freshValueTypes)) )
    in
    ( used,
      if used then { func with S.blocks; freshValueTypes = types } else func )

let fuse ids functions =
  let resolve name = StringOrder.Map.find_opt name ids in
  let plan =
    let filterIds =
      List.filter_map resolve
        [
          "Darklang.Stdlib.List.filter_i64"; "Darklang.Stdlib.List.__filter_i64";
        ]
      |> List.fold_left
           (fun map id -> FunctionIdMap.add id () map)
           FunctionIdMap.empty
    in
    if FunctionIdMap.isEmpty filterIds || StringOrder.Map.mem name ids then None
    else
      let* worker =
        match
          ( resolve "Darklang.Stdlib.List.__length_i64",
            resolve "Darklang.Stdlib.List.__ownedBuffer_i64",
            resolve "Darklang.Stdlib.List.__keptVector_i64" )
        with
        | Some length, Some owned, Some finish ->
            Some (buffered length owned finish)
        | _ ->
            let* head = resolve "Darklang.Stdlib.List.__headUnsafe_i64" in
            let* tail = resolve "Darklang.Stdlib.List.__tail_i64" in
            let* push = resolve "Darklang.Stdlib.List.__push_i64" in
            let* reverse = resolve "Builtin.listReverse_i64" in
            Some (build head tail push reverse)
      in
      Some (filterIds, worker)
  in
  match plan with
  | None -> (functions, [])
  | Some (filterIds, worker) ->
      let comparisons =
        List.fold_left
          (fun map func ->
            match comparison func with
            | Some position -> FunctionIdMap.add func.S.id position map
            | None -> map)
          FunctionIdMap.empty functions
      in
      if FunctionIdMap.isEmpty comparisons then (functions, [])
      else
        let used, functions =
          List.fold_left_map
            (fun used func ->
              let changed, func = rewrite filterIds comparisons worker func in
              (used || changed, func))
            false functions
        in
        (functions, if used then [ worker ] else [])
