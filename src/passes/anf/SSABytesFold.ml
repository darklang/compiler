(* SSABytesFold.ml - Fold an unshared byte-list conversion directly over its buffer. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap

let ( let* ) = Option.bind
let word n = A.IntLiteral (A.Int64 n)
let var id = A.Var id

let worker name accumulator callback =
  let bind typ op state =
    let ((id, _) as binding), state = SSAListBounds.bind op typ state in
    (var id, binding, state)
  in
  let param typ (gen, types) =
    let id, gen = A.freshVar gen in
    ({ A.id; typ }, (gen, M.add id typ types))
  in
  let bytes, state = param AST.TBlob (A.VarGen 4000, M.empty) in
  let initial, state = param accumulator state in
  let fn, state = param callback state in
  let index, state = param AST.TInt64 state in
  let current, state = param accumulator state in
  let ptr, loadPtr, state =
    bind AST.TInternalRawPtr (A.BlobToRawPtr (var bytes.A.id)) state
  in
  let length, loadLength, state =
    bind AST.TInt64 (A.RawGet (ptr, word 8L, Some AST.TInt64)) state
  in
  let limit, endOffset, state =
    bind AST.TInt64 (A.Prim (A.Add, length, word 16L)) state
  in
  let indexValue = var index.A.id in
  let more, check, state =
    bind AST.TBool (A.Prim (A.Lt, indexValue, limit)) state
  in
  let value, load, state =
    bind AST.TUInt8 (A.RawGetByte (ptr, indexValue)) state
  in
  let next, update, state =
    bind accumulator
      (A.ClosureCall (var fn.A.id, [ var current.A.id; value ]))
      state
  in
  let nextIndex, advance, (_, types) =
    bind AST.TInt64 (A.Prim (A.Add, indexValue, word 1L)) state
  in
  let entry = S.Label 0
  and header = S.Label 1
  and body = S.Label 2
  and finish = S.Label 3 in
  let block label parameters operations terminator =
    (label, { S.label; parameters; operations; terminator })
  in
  {
    S.id = AST.generatedFunctionId name;
    name;
    typedParams = [ bytes; initial; fn ];
    returnType = accumulator;
    returnOwnership = A.OwnedReturn;
    entry;
    blocks =
      S.LabelMap.of_list
        [
          block entry []
            [ loadPtr; loadLength; endOffset ]
            (S.Jump (header, [ word 16L; var initial.A.id ]));
          block header [ index; current ] [ check ]
            (S.Branch (more, body, finish));
          block body [] [ load; update; advance ]
            (S.Jump (header, [ nextIndex; next ]));
          block finish [] [] (S.Return (var current.A.id));
        ];
    freshValueTypes = types;
    entryRetained = [];
  }

let fuse functionIds registry functions =
  let toList =
    List.filter_map
      (fun name -> StringOrder.Map.find_opt name functionIds)
      [ "Darklang.Stdlib.Bytes.toList"; "Darklang.Stdlib.__Bytes.toList" ]
  in
  let folds =
    StringOrder.Map.fold
      (fun name id folds ->
        if
          String.starts_with ~prefix:"Darklang.Stdlib.List.fold_u8_" name
          || String.starts_with ~prefix:"Darklang.Stdlib.List.__fold_u8_" name
        then FunctionIdMap.add id () folds
        else folds)
      functionIds FunctionIdMap.empty
  in
  let rewrite workers (func : S.functionDef) =
    let hasProducer =
      S.LabelMap.exists
        (fun _ block ->
          List.exists
            (function
              | _, (A.Call (target, [ _ ]) | A.BorrowedCall (target, [ _ ])) ->
                  List.mem target toList
              | _ -> false)
            block.S.operations)
        func.S.blocks
    in
    if not hasProducer then (workers, func)
    else
      let uses = SSAOptimization.useCounts func in
      let definitions =
        S.LabelMap.fold
          (fun _ block defs ->
            List.fold_left
              (fun defs (id, operation) -> M.add id operation defs)
              defs block.S.operations)
          func.S.blocks M.empty
      in
      let rec producer removed = function
        | A.Var id when M.find_opt id uses = Some 1 -> (
            match M.find_opt id definitions with
            | Some
                (A.Call (target, [ bytes ]) | A.BorrowedCall (target, [ bytes ]))
              when List.mem target toList ->
                Some (bytes, id :: removed)
            | Some (A.Atom alias | A.TypedAtom (alias, _)) ->
                producer (id :: removed) alias
            | _ -> None)
        | _ -> None
      in
      let returnType target result =
        match M.find_opt result func.S.freshValueTypes with
        | Some typ -> Some typ
        | None -> (
            match FunctionIdMap.tryFind target registry with
            | Some
                ( _,
                  AST.TFunction
                    ([ AST.TList AST.TUInt8; accumulator; _ ], output) )
              when accumulator = output ->
                Some output
            | _ ->
                if
                  S.LabelMap.exists
                    (fun _ block -> block.S.terminator = S.Return (var result))
                    func.S.blocks
                then Some func.S.returnType
                else None)
      in
      let edits, workers =
        S.LabelMap.fold
          (fun _ block current ->
            List.fold_left
              (fun ((edits, workers) as current) (id, op) ->
                let edit =
                  let* target, values, initial, callback =
                    match op with
                    | A.Call (target, [ values; initial; callback ])
                    | A.BorrowedCall (target, [ values; initial; callback ])
                      when FunctionIdMap.containsKey target folds ->
                        Some (target, values, initial, callback)
                    | _ -> None
                  in
                  let* bytes, removed = producer [] values in
                  if
                    List.exists
                      (fun id -> var id = initial || var id = callback)
                      removed
                  then None
                  else
                    let workerName =
                      func.S.name ^ "__fold_bytes_"
                      ^ AST.functionIdString target
                    in
                    let workerId = AST.generatedFunctionId workerName in
                    let* worker =
                      match FunctionIdMap.tryFind workerId workers with
                      | Some worker -> Some worker
                      | None when StringOrder.Map.mem workerName functionIds ->
                          None
                      | None ->
                          let* accumulator = returnType target id in
                          let callback =
                            AST.TFunction
                              ([ accumulator; AST.TUInt8 ], accumulator)
                          in
                          Some (worker workerName accumulator callback)
                    in
                    let edits =
                      List.fold_left
                        (fun edits id -> M.add id None edits)
                        edits removed
                    in
                    Some
                      ( M.add id
                          (Some
                             (A.Call (worker.S.id, [ bytes; initial; callback ])))
                          edits,
                        FunctionIdMap.add workerId worker workers )
                in
                Option.value edit ~default:current)
              current block.S.operations)
          func.S.blocks (M.empty, workers)
      in
      if M.is_empty edits then (workers, func)
      else
        let blocks =
          S.LabelMap.map
            (fun block ->
              let operations =
                List.filter_map
                  (fun ((id, _) as binding) ->
                    match M.find_opt id edits with
                    | None -> Some binding
                    | Some replacement ->
                        Option.map (fun op -> (id, op)) replacement)
                  block.S.operations
              in
              { block with S.operations })
            func.S.blocks
        in
        let types =
          M.fold
            (fun id edit types ->
              if edit = None then M.remove id types else types)
            edits func.S.freshValueTypes
        in
        (workers, { func with S.blocks; freshValueTypes = types })
  in
  if toList = [] || FunctionIdMap.isEmpty folds then (functions, [])
  else
    let workers, functions =
      List.fold_left_map rewrite FunctionIdMap.empty functions
    in
    (functions, List.of_seq (FunctionIdMap.values workers))
