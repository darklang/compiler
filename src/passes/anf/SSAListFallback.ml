(* SSAListFallback.ml - Return a checked update's input on the failure edge.
   Move the caller's choice into the callee before ownership inference, so
   the input does not have to survive the successful update. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = RcTypeFacts.TempMap
module F = FunctionIdMap
module B = S.LabelMap

let ( let* ) = Option.bind

type layout = { ok : int64; error : int64 }

let resultLayout ctx =
  let owner = "Darklang.Stdlib.Result.Result" in
  let tag case =
    match
      StringOrder.Map.find_opt
        (owner ^ "." ^ case)
        ctx.RcTypeFacts.variantLookup
    with
    | Some (declared, _, tag, [ _ ]) when declared = owner ->
        Some (Int64.of_int tag)
    | _ -> None
  in
  let* ok = tag "Ok" in
  let* error = tag "Error" in
  if ok = error then None else Some { ok; error }

let identity name =
  let name = name ^ "$orInput0" in
  (AST.generatedFunctionId name, name)

(* Prove the result on every exit. The error carries an immediate index
   error, so removing its box discards no owned payload. Preserve every
   operation preceding the constructor, including argument evaluation and
   the producer's actual bounds check. *)
let worker ctx layout remaining (func : S.functionDef) =
  match (func.S.typedParams, func.S.returnType) with
  | input :: _, AST.TSum (_, [ list; error ])
    when input.A.typ = list
         && RcSSAConsumingCalls.checkedListResult ctx func.S.returnType
         && func.S.returnOwnership = A.OwnedReturn
         && func.S.entryRetained = [] -> (
      let size =
        B.fold (fun _ b n -> n + 1 + List.length b.S.operations) func.S.blocks 0
      in
      if size > 64 || size > remaining then None
      else
        let uses = SSAOptimization.useCounts func in
        let build label block state =
          let* blocks, types, success, failure = state in
          let add block types success failure =
            Some (B.add label block blocks, types, success, failure)
          in
          match block.S.terminator with
          | S.Branch _ | S.Jump _ -> add block types success failure
          | S.Return (A.Var result) -> (
              match List.rev block.S.operations with
              | ( id,
                  A.RecordAlloc (desc, [ A.IntLiteral (A.Int64 tag); payload ])
                )
                :: rest
                when id = result
                     && desc.A.valueType = func.S.returnType
                     && M.find_opt id uses = Some 1 -> (
                  let finish value success failure =
                    add
                      {
                        block with
                        S.operations = List.rev rest;
                        terminator = S.Return value;
                      }
                      (M.remove id types) success failure
                  in
                  match (desc.A.fields, payload) with
                  | [ (_, AST.TInt64); (_, typ) ], A.Var v
                    when tag = layout.ok && typ = list
                         && M.find_opt v types = Some list ->
                      finish payload true failure
                  | [ (_, AST.TInt64); (_, typ) ], A.IntLiteral _
                    when tag = layout.error && typ = error ->
                      finish (A.Var input.A.id) success true
                  | _ -> None)
              | _ -> None)
          | S.Return _ -> None
        in
        match
          B.fold build func.S.blocks
            (Some (B.empty, func.S.freshValueTypes, false, false))
        with
        | Some (blocks, freshValueTypes, true, true) ->
            let id, name = identity func.S.name in
            Some
              ( {
                  func with
                  S.id;
                  name;
                  returnType = list;
                  blocks;
                  freshValueTypes;
                },
                remaining - size )
        | _ -> None)
  | _ -> None

(* A generated entry in the registry is the proof exported across units.
   A matching tag test alone never licenses consuming an input. *)
let published registry target args types result source =
  match F.tryFind target registry with
  | Some
      ( name,
        AST.TFunction
          ( ((AST.TList _ as input) :: _ as params),
            (AST.TSum ("Darklang.Stdlib.Result.Result", [ output; error ]) as
             resultType) ) )
    when input = output
         && List.length params = List.length args
         && M.find_opt result types = Some resultType
         && M.find_opt source types = Some input ->
      let id, workerName = identity name in
      if F.tryFind id registry = Some (workerName, AST.TFunction (params, input))
      then Some (id, input, error)
      else None
  | _ -> None

(* The two arms must agree on their continuation. Nothing may depend on the
   Result or either projection after the match has been eliminated. *)
let continuation source payload result ok err =
  match (ok.S.terminator, err.S.terminator) with
  | S.Return (A.Var value), S.Return (A.Var fallback)
    when value = payload && fallback = source ->
      Some (S.Return (A.Var result))
  | S.Jump (next, [ A.Var value ]), S.Jump (other, [ A.Var fallback ])
    when next = other && value = payload && fallback = source ->
      Some (S.Jump (next, [ A.Var result ]))
  | _ -> None

let redirect layout registry (func : S.functionDef) =
  let uses = lazy (SSAOptimization.useCounts func) in
  let predecessors = lazy (SSAOptimization.predecessorCounts func) in
  let used id count = M.find_opt id (Lazy.force uses) = Some count in
  let arm blocks label =
    let* block = B.find_opt label blocks in
    if
      label <> func.S.entry && block.S.parameters = []
      && B.find_opt label (Lazy.force predecessors) = Some 1
    then Some block
    else None
  in
  let projection result typ = function
    | [ (raw, A.TupleGet (A.Var r, 1)); (v, A.TypedAtom (A.Var field, t)) ]
      when r = result && field = raw && t = typ && used raw 1 ->
        Some v
    | [ (v, A.TupleGet (A.Var r, 1)) ] when r = result -> Some v
    | _ -> None
  in
  let replace blocks types block test yes no =
    match List.rev block.S.operations with
    | (condition, A.Prim (A.Eq, A.Var tested, A.IntLiteral (A.Int64 index)))
      :: (tag, A.TupleGet (A.Var selected, 0))
      :: (result, A.Call (target, (A.Var source :: _ as args)))
      :: prefix
      when condition = test && tested = tag && result = selected && yes <> no ->
        let* id, list, error =
          published registry target args types result source
        in
        let* good, bad =
          if index = layout.ok then Some (yes, no)
          else if index = layout.error then Some (no, yes)
          else None
        in
        let* ok = arm blocks good in
        let* err = arm blocks bad in
        let* payload = projection result list ok.S.operations in
        let* count =
          match err.S.operations with
          | [] -> Some 2
          | ops ->
              let* unused = projection result error ops in
              if M.mem unused (Lazy.force uses) then None else Some 3
        in
        let* terminator = continuation source payload result ok err in
        if not (used tag 1 && used test 1 && used result count && used payload 1)
        then None
        else
          let operations =
            List.rev_append prefix [ (result, A.Call (id, args)) ]
          in
          let block = { block with S.operations; terminator } in
          let forget map (v, _) = M.remove v map in
          let types =
            List.fold_left forget
              (M.remove tag (M.remove test types))
              (ok.S.operations @ err.S.operations)
          in
          Some
            ( blocks |> B.remove good |> B.remove bad
              |> B.add block.S.label block,
              M.add result list types )
    | _ -> None
  in
  let visit _ block ((blocks, types) as state) =
    match block.S.terminator with
    | S.Branch (A.Var test, yes, no) ->
        Option.value ~default:state (replace blocks types block test yes no)
    | _ -> state
  in
  let blocks, freshValueTypes =
    B.fold visit func.S.blocks (func.S.blocks, func.S.freshValueTypes)
  in
  { func with S.blocks; freshValueTypes }

let specialize ctx functions =
  match resultLayout ctx with
  | None -> (functions, [])
  | Some layout ->
      (* Publish a bounded set even in units whose callers are compiled later.
         The ordinary checked entry remains available for all other uses. *)
      let add ((workers, budget) as state) func =
        match worker ctx layout budget func with
        | None -> state
        | Some (entry, remaining) -> (entry :: workers, remaining)
      in
      let workers, _ = List.fold_left add ([], 1024) functions in
      let registry = S.extendRegistry workers ctx.RcTypeFacts.funcReg in
      (List.map (redirect layout registry) functions, workers)
