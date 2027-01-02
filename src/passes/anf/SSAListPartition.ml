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

let comparison functions (func : S.functionDef) =
  match func.S.typedParams with
  | [ env; value ]
    when value.A.typ = AST.TInt64
         && func.S.returnType = AST.TBool
         && env.A.typ = AST.TTuple [ AST.TInt64; AST.TInt64 ]
         && S.LabelMap.cardinal func.S.blocks = 1 -> (
      let* block = S.LabelMap.find_opt func.S.entry func.S.blocks in
      let operations =
        List.map
          (fun (id, op) ->
            (id, SSATraversal.expandPrimitive (Lazy.force functions) op))
          block.S.operations
      in
      let definitions =
        List.fold_left
          (fun defs (id, op) -> M.add id op defs)
          M.empty operations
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
      (* Int64 subtraction wraps, so a zero difference proves equality
         even across overflow. Its sign cannot prove ordering. *)
      let difference =
        match M.find_opt result definitions with
        | Some (A.Prim (A.Eq, left, right)) -> (
            match (resolve definitions left, resolve definitions right) with
            | A.Var id, A.IntLiteral (A.Int64 0L)
            | A.IntLiteral (A.Int64 0L), A.Var id -> (
                match M.find_opt id definitions with
                | Some (A.Prim (A.Sub, a, b))
                  when (resolve definitions a = var value.A.id && isPivot b)
                       || (resolve definitions b = var value.A.id && isPivot a)
                  ->
                    Some id
                | _ -> None)
            | _ -> None)
        | _ -> None
      in
      let pure =
        List.for_all
          (function
            | _, (A.Atom _ | A.TypedAtom _) -> true
            | _, A.TupleGet (source, 1) -> source = var env.A.id
            | id, A.Prim _ -> id = result || Some id = difference
            | _ -> false)
          operations
      in
      if not pure then None
      else if Option.is_some difference then Some 1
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

let build head tail push reverse =
  let bind typ op state =
    let ((id, _) as binding), state = SSAListBounds.bind op typ state in
    (var id, binding, state)
  in
  let param typ (gen, types) =
    let id, gen = A.freshVar gen in
    ({ A.id; typ }, (gen, M.add id typ types))
  in
  let source, state = param listType (A.VarGen 4000, M.empty) in
  let pivot, state = param AST.TInt64 state in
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
  let returnType = AST.TTuple [ listType; listType; listType ] in
  let result, pack, (_, types) =
    bind returnType (A.TupleAlloc (List.map fst reversed)) state
  in
  let name = "__dark_list_partition_i64" in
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

(* Large scalar lists already use the native owned-buffer path for filter.
   Make one input copy and stream it to three independently sized outputs. *)
let buffered length owned finish (short : S.functionDef) =
  let bind typ op state =
    let ((id, _) as operation), state = SSAListBounds.bind op typ state in
    (var id, operation, state)
  in
  let param (gen, types) =
    let id, gen = A.freshVar gen in
    ({ A.id; typ = AST.TInt64 }, (gen, M.add id AST.TInt64 types))
  in
  let state = (S.freshValueGenerator short, short.S.freshValueTypes) in
  let index, state = param state in
  let counters, state =
    let a, state = param state in
    let b, state = param state in
    let c, state = param state in
    ([ a; b; c ], state)
  in
  let args = List.map (fun p -> var p.A.id) short.S.typedParams in
  let* source, pivot =
    match args with [ source; pivot ] -> Some (source, pivot) | _ -> None
  in
  let size, count, state =
    bind AST.TInt64 (A.Call (length, [ source ])) state
  in
  let large, checkSize, state =
    bind AST.TBool (A.Prim (A.Gt, size, word 32L)) state
  in
  let bytes, scale, state =
    bind AST.TInt64 (A.Prim (A.Mul, size, word 8L)) state
  in
  let input, copy, state =
    bind AST.TInternalRawPtr (A.Call (owned, [ source; size ])) state
  in
  let state, outputs =
    List.fold_left_map
      (fun state _ ->
        let pointer, alloc, state =
          bind AST.TInternalRawPtr (A.RawAlloc bytes) state
        in
        (state, (pointer, alloc)))
      state counters
  in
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
  and small = S.Label 9 in
  let block label parameters operations terminator =
    (label, { S.label; parameters; operations; terminator })
  in
  let state, append =
    List.fold_left_map
      (fun state (position, ((counter : A.typedParam), (ptr, _))) ->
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
      (List.mapi (fun n item -> (n, item)) (List.combine counters outputs))
  in
  let _, release, state =
    bind AST.TUnit (A.RawFreeSized (input, bytes)) state
  in
  let state, results =
    List.fold_left_map
      (fun state ((counter : A.typedParam), (ptr, _)) ->
        let result, convert, state =
          bind listType (A.Call (finish, [ ptr; size; var counter.A.id ])) state
        in
        (state, (result, convert)))
      state
      (List.combine counters outputs)
  in
  let ret, pack, state =
    bind short.S.returnType (A.TupleAlloc (List.map fst results)) state
  in
  let fallback, fallbackCall, (_, types) =
    bind short.S.returnType (A.Call (short.S.id, args)) state
  in
  let name = short.S.name ^ "_buffered" in
  Some
    {
      short with
      S.id = AST.generatedFunctionId name;
      name;
      entry;
      freshValueTypes = types;
      blocks =
        S.LabelMap.of_list
          ([
             block entry [] [ count; checkSize ] (S.Branch (large, init, small));
             block init []
               (scale :: copy :: List.map snd outputs)
               (S.Jump (loop, [ word 0L; word 0L; word 0L; word 0L ]));
             block loop (index :: counters) [ check ]
               (S.Branch (more, body, done_));
             block body [] [ load; advance; less ]
               (S.Branch (isLower, S.Label 5, compareEqual));
             block compareEqual [] [ equals ]
               (S.Branch (isEqual, S.Label 6, S.Label 7));
             block small [] [ fallbackCall ] (S.Return fallback);
             block done_ []
               ((release :: List.map snd results) @ [ pack ])
               (S.Return ret);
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
      let types = SSATraversal.rewriteTypes edits types in
      ( S.LabelMap.add label (SSATraversal.rewriteBlock edits block) blocks,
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
    let* head = resolve "Darklang.Stdlib.List.__headUnsafe_i64" in
    let* tail = resolve "Darklang.Stdlib.List.__tail_i64" in
    let* push = resolve "Darklang.Stdlib.List.__push_i64" in
    let* reverse = resolve "Builtin.listReverse_i64" in
    let filterIds =
      List.filter_map resolve
        [
          "Darklang.Stdlib.List.filter_i64"; "Darklang.Stdlib.List.__filter_i64";
        ]
      |> List.fold_left
           (fun map id -> FunctionIdMap.add id () map)
           FunctionIdMap.empty
    in
    if
      FunctionIdMap.isEmpty filterIds
      || StringOrder.Map.mem "__dark_list_partition_i64" ids
    then None
    else
      let short = build head tail push reverse in
      let large =
        let* length = resolve "Darklang.Stdlib.List.__length_i64" in
        let* owned = resolve "Darklang.Stdlib.List.__ownedBuffer_i64" in
        let* finish = resolve "Darklang.Stdlib.List.__keptVector_i64" in
        if StringOrder.Map.mem (short.S.name ^ "_buffered") ids then None
        else buffered length owned finish short
      in
      let worker, workers =
        match large with
        | Some worker -> (worker, [ short; worker ])
        | None -> (short, [ short ])
      in
      Some (filterIds, worker, workers)
  in
  match plan with
  | None -> (functions, [])
  | Some (filterIds, worker, workers) ->
      let definitions =
        lazy
          (List.fold_left
             (fun defs (f : S.functionDef) ->
               if
                 f.S.returnType = AST.TBool
                 && S.LabelMap.cardinal f.S.blocks = 1
               then FunctionIdMap.add f.S.id f defs
               else defs)
             FunctionIdMap.empty functions)
      in
      let comparisons =
        List.fold_left
          (fun map func ->
            match comparison definitions func with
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
        (functions, if used then workers else [])
