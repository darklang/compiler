(* SSAScalarFold.ml - Keep a private scalar accumulator across specialized list traversal calls. *)

[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap
module Values = ANFEffects.TempSet
module F = FunctionIdMap

module Labels = Set.Make (struct
  type t = S.label

  let compare (S.Label left) (S.Label right) = Int.compare left right
end)

let ( let* ) = Option.bind
let word n = A.IntLiteral (A.Int64 (Int64.mul 8L (Int64.of_int n)))

let scalar = function
  | AST.TBool | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8
  | AST.TUInt16 | AST.TUInt32 | AST.TUInt64 | AST.TFloat64 ->
      true
  | _ -> false

let direct = function
  | A.Call (callee, args)
  | A.BorrowedCall (callee, args)
  | A.TailCall (callee, args) ->
      Some (callee, args)
  | _ -> None

let rec index predicate offset = function
  | [] -> None
  | value :: rest ->
      if predicate value then Some offset else index predicate (offset + 1) rest

let choose ~at replace values =
  List.mapi (fun i value -> if i = at then replace else value) values

type member = {
  source : S.functionDef;
  accumulator : A.typedParam;
  position : int;
}

let stateType tuple (func : S.functionDef) id =
  M.find_opt id func.S.freshValueTypes = Some tuple

let isState tuple func = function
  | A.Var id -> stateType tuple func id
  | _ -> false

let isCurrent current = function
  | A.Var id -> Values.mem id current
  | _ -> false

(* A call or construction replaces the current aggregate. Every read,
   forwarded value and return must still refer to that version on its path.
   This permits sharing a private state slot across recursive calls. *)
let verifyMember definitions tuple member =
  let func = member.source in
  let isState = isState tuple func in
  let escape operation =
    Values.exists (stateType tuple func) (ANFEffects.cexprTempUses operation)
  in
  let verifyCall current out operation =
    let* callee, args = direct operation in
    let* (definition : S.functionDef) = F.tryFind callee definitions in
    let* position = index isState 0 args in
    match
      (List.filter isState args, List.nth_opt definition.S.typedParams position)
    with
    | [ arg ], Some accumulator
      when isCurrent current arg && accumulator.A.typ = tuple
           && definition.S.returnType = tuple ->
        Some
          (Values.singleton out, { source = definition; accumulator; position })
    | _ -> None
  in
  let rec block remaining stack reached label current dependencies =
    if remaining = 0 || Labels.mem label stack then None
    else
      let* (block : S.block) = S.LabelMap.find_opt label func.S.blocks in
      let step state (id, operation) =
        let* current, dependencies = state in
        let madeState = stateType tuple func id in
        match operation with
        | (A.Atom value | A.TypedAtom (value, _))
          when madeState && isCurrent current value ->
            Some (Values.add id current, dependencies)
        | A.TupleGet (source, _) when isCurrent current source && not madeState
          ->
            Some (current, dependencies)
        | A.TupleAlloc fields when madeState && not (List.exists isState fields)
          ->
            Some (Values.singleton id, dependencies)
        | operation when madeState ->
            let* current, dependency = verifyCall current id operation in
            Some (current, dependency :: dependencies)
        | operation when not (escape operation) -> Some (current, dependencies)
        | _ -> None
      in
      let* current, dependencies =
        List.fold_left step (Some (current, dependencies)) block.S.operations
      in
      let reached = Labels.add label reached
      and stack = Labels.add label stack in
      let descend = block_for_target (remaining - 1) stack in
      match block.S.terminator with
      | S.Return value when isCurrent current value ->
          Some (remaining - 1, reached, dependencies)
      | S.Jump (label, args) -> descend reached label current dependencies args
      | S.Branch (condition, yes, no) when not (isState condition) ->
          let* remaining, reached, dependencies =
            descend reached yes current dependencies []
          in
          block_for_target remaining stack reached no current dependencies []
      | _ -> None
  and block_for_target remaining stack reached label current dependencies args =
    let* (target : S.block) = S.LabelMap.find_opt label func.S.blocks in
    let rec transfer current args params =
      match (args, params) with
      | [], [] -> Some current
      | arg :: rest, (param : A.typedParam) :: params ->
          if param.A.typ = tuple then
            if isCurrent current arg then
              transfer (Values.add param.A.id current) rest params
            else None
          else if isState arg then None
          else transfer current rest params
      | _ -> None
    in
    let* current = transfer current args target.S.parameters in
    block remaining stack reached label current dependencies
  in
  let* _, reached, dependencies =
    block 64 Labels.empty Labels.empty func.S.entry
      (Values.singleton member.accumulator.A.id)
      []
  in
  if Labels.cardinal reached = S.LabelMap.cardinal func.S.blocks then
    Some dependencies
  else None

let collect definitions tuple root =
  let rec walk remaining known = function
    | [] -> Some known
    | member :: pending -> (
        let source = member.source in
        match F.tryFind source.S.id known with
        | Some existing when existing.position = member.position ->
            walk remaining known pending
        | Some _ -> None
        | None when remaining = 0 -> None
        | None ->
            let* dependencies = verifyMember definitions tuple member in
            walk (remaining - 1)
              (F.add source.S.id member known)
              (dependencies @ pending))
  in
  walk 8 F.empty [ root ]

let createVersions tuple fields root names members =
  let identity (func : S.functionDef) =
    let name =
      func.S.name ^ "__scalar_state_" ^ AST.functionIdString root.source.S.id
    in
    (AST.generatedFunctionId name, name)
  in
  if
    F.exists
      (fun _ member -> StringOrder.Set.mem (snd (identity member.source)) names)
      members
  then None
  else
    let rawType = AST.TInternalRawPtr in
    let rawWorker _ member =
      let func = member.source and pointer = A.Var member.accumulator.A.id in
      let isState = isState tuple func in
      let id, name = identity func in
      let fresh typ (gen, types) =
        let id, gen = A.freshVar gen in
        (id, (gen, M.add id typ types))
      in
      let operations state (id, operation) =
        if stateType tuple func id then
          match operation with
          | A.Atom _ | A.TypedAtom _ -> (state, [])
          | A.TupleAlloc values ->
              List.fold_left_map
                (fun state (i, (typ, value)) ->
                  let store, state = fresh AST.TUnit state in
                  (state, (store, A.RawSlotInit (pointer, word i, value, typ))))
                state
                (List.mapi
                   (fun i pair -> (i, pair))
                   (List.combine fields values))
          | operation -> (
              match direct operation with
              | Some (callee, args) -> (
                  match F.tryFind callee members with
                  | Some target ->
                      let targetId, _ = identity target.source in
                      let gen, types = state in
                      let args = choose ~at:target.position pointer args in
                      ( (gen, M.add id AST.TUnit types),
                        [ (id, A.Call (targetId, args)) ] )
                  | None -> Crash.crash "Scalar fold lost a traversal member")
              | None -> Crash.crash "Scalar fold lost a state operation")
        else
          match operation with
          | A.TupleGet (source, i) when isState source ->
              ( state,
                [ (id, A.RawGet (pointer, word i, List.nth_opt fields i)) ] )
          | _ -> (state, [ (id, operation) ])
      in
      let types =
        M.filter (fun _ typ -> typ <> tuple) func.S.freshValueTypes
        |> M.add member.accumulator.A.id rawType
      in
      let blocks, (_, types) =
        S.LabelMap.fold
          (fun label (block : S.block) (blocks, state) ->
            let state, operations =
              List.fold_left_map operations state block.S.operations
            in
            let terminator =
              match (block.S.terminator, List.rev block.S.operations) with
              | S.Return (A.Var returned), (id, operation) :: _
                when id = returned && stateType tuple func id
                     && Option.is_some (direct operation) ->
                  S.Return (A.Var id)
              | S.Return _, _ -> S.Return A.UnitLiteral
              | S.Jump (target, args), _ ->
                  S.Jump
                    (target, List.filter (fun arg -> not (isState arg)) args)
              | (S.Branch _ as branch), _ -> branch
            in
            ( S.LabelMap.add label
                {
                  block with
                  S.operations = List.concat operations;
                  parameters =
                    List.filter
                      (fun (param : A.typedParam) -> param.A.typ <> tuple)
                      block.S.parameters;
                  terminator;
                }
                blocks,
              state ))
          func.S.blocks
          (S.LabelMap.empty, (S.freshValueGenerator func, types))
      in
      {
        func with
        S.id;
        name;
        blocks;
        freshValueTypes = types;
        returnType = AST.TUnit;
        typedParams =
          choose ~at:member.position
            { member.accumulator with A.typ = rawType }
            func.S.typedParams;
      }
    in
    let func = root.source in
    let bind typ expression (gen, types) =
      let id, gen = A.freshVar gen in
      (A.Var id, (id, expression), (gen, M.add id typ types))
    in
    let args =
      List.map
        (fun (param : A.typedParam) -> A.Var param.A.id)
        func.S.typedParams
    in
    let pointer, allocate, state =
      bind rawType
        (A.RawAlloc (word (List.length fields)))
        (S.freshValueGenerator func, func.S.freshValueTypes)
    in
    let state, initialize =
      List.fold_left_map
        (fun state (i, typ) ->
          let value, load, state =
            bind typ (A.TupleGet (A.Var root.accumulator.A.id, i)) state
          in
          let _, store, state =
            bind AST.TUnit (A.RawSlotInit (pointer, word i, value, typ)) state
          in
          (state, [ load; store ]))
        state
        (List.mapi (fun i typ -> (i, typ)) fields)
    in
    let workerId, _ = identity func in
    let _, run, state =
      bind AST.TUnit
        (A.Call (workerId, choose ~at:root.position pointer args))
        state
    in
    let state, loaded =
      List.fold_left_map
        (fun state (i, typ) ->
          let value, load, state =
            bind typ (A.RawGet (pointer, word i, Some typ)) state
          in
          (state, (value, load)))
        state
        (List.mapi (fun i typ -> (i, typ)) fields)
    in
    let _, free, state =
      bind AST.TUnit (A.RawFreeSized (pointer, word (List.length fields))) state
    in
    let result, pack, (_, types) =
      bind tuple (A.TupleAlloc (List.map fst loaded)) state
    in
    let entry : S.block =
      {
        S.label = func.S.entry;
        parameters = [];
        operations =
          [ allocate ] @ List.concat initialize @ [ run ] @ List.map snd loaded
          @ [ free; pack ];
        terminator = S.Return result;
      }
    in
    Some
      ( {
          func with
          S.blocks = S.LabelMap.singleton func.S.entry entry;
          freshValueTypes = types;
        },
        F.toList (F.map rawWorker members) )

let lower functionNames cloneOrigins functions =
  let definitions =
    F.ofList (List.map (fun (f : S.functionDef) -> (f.S.id, f)) functions)
  in
  let names =
    StringOrder.Set.of_list
      (List.map (fun (f : S.functionDef) -> f.S.name) functions)
  in
  let origins, groups =
    List.fold_left_map
      (fun origins (source : S.functionDef) ->
        let candidate =
          let* original = F.tryFind source.S.id cloneOrigins in
          let* name = F.tryFind original functionNames in
          let fold = "Darklang.Stdlib.List.__fold" in
          if name <> fold && not (String.starts_with ~prefix:(fold ^ "_") name)
          then None
          else
            match (source.S.typedParams, source.S.returnType) with
            | ( { A.typ = AST.TList _; _ } :: accumulator :: _,
                (AST.TTuple fields as tuple) )
              when accumulator.A.typ = tuple
                   && List.length fields >= 2
                   && List.length fields <= 4
                   && List.for_all scalar fields ->
                let root = { source; accumulator; position = 1 } in
                let* members = collect definitions tuple root in
                createVersions tuple fields root names members
            | _ -> None
        in
        match candidate with
        | Some (wrapper, workers) ->
            let origins =
              List.fold_left
                (fun origins (original, (worker : S.functionDef)) ->
                  F.add worker.S.id original origins)
                origins workers
            in
            (origins, wrapper :: List.map snd workers)
        | None -> (origins, [ source ]))
      cloneOrigins functions
  in
  (List.concat groups, origins)
