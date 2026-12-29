(* RcSSAConsumingCalls.ml - Infer demand for consuming collection entries on final SSA. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module Set = RcValueFacts.TempSet
module O = OwnedIR
module Map = FunctionIdMap

type target = { worker : AST.functionId; consumedIndex : int }

type plan = {
  targets : target Map.t;
  contracts : O.callSignature Map.t;
  workers : (AST.functionId * A.tempId * S.functionDef) list;
}

let listType = AST.TList AST.TInt64

let eligibleCollection = function
  | AST.TList AST.TInt64 | AST.TDict (AST.TInt64, (AST.TInt64 | AST.TBool)) ->
      true
  | _ -> false

let canConsume head rest result =
  if head = listType then
    List.for_all (( = ) AST.TInt64) rest
    && (result = listType
       || result
          = AST.TSum
              ( "Darklang.Stdlib.Result.Result",
                [ listType; AST.TSum ("Darklang.Stdlib.List.IndexError", []) ]
              ))
  else
    eligibleCollection head && result = head
    && List.for_all
         (function AST.TInt64 | AST.TBool -> true | _ -> false)
         rest

let signature : AST.semanticType -> (int * O.callSignature) option = function
  | AST.TFunction (params, result) -> (
      let indexed = List.mapi (fun index typ -> (index, typ)) params in
      match List.filter (fun (_, typ) -> eligibleCollection typ) indexed with
      | [ (consumedIndex, collection) ] ->
          let otherTypes =
            List.filter_map
              (fun (index, typ) ->
                if index = consumedIndex then None else Some typ)
              indexed
          in
          if canConsume collection otherTypes result then
            Some
              ( consumedIndex,
                {
                  O.parameters =
                    List.map
                      (fun (index, _) ->
                        if index = consumedIndex then O.ConsumedCallParameter
                        else O.UnmanagedCallParameter)
                      indexed;
                  result = O.ProducedCallResult;
                } )
          else None
      | _ -> None)
  | _ -> None

(* Only a parameter or a directly produced collection can fund a transfer. For
   these roots, only ordinary calls and returns may use their reference. *)
let directUses (func : S.functionDef) =
  let add id set =
    match RcTypeFacts.TempMap.find_opt id func.S.freshValueTypes with
    | Some typ when eligibleCollection typ -> Set.add id set
    | _ -> set
  in
  let inputs =
    List.fold_left
      (fun set (p : A.typedParam) -> add p.A.id set)
      Set.empty func.S.typedParams
  in
  let candidates, excluded =
    S.LabelMap.fold
      (fun _ block state ->
        let candidates, excluded =
          List.fold_left
            (fun (candidates, excluded) (id, op) ->
              match op with
              | A.Call _ -> (add id candidates, excluded)
              | _ -> (candidates, ANFEffects.addCExprUses op excluded))
            state block.S.operations
        in
        match block.S.terminator with
        | S.Jump (_, args) ->
            (candidates, List.fold_right ANFEffects.addAtomUse args excluded)
        | S.Return _ | S.Branch _ -> (candidates, excluded))
      func.S.blocks (inputs, Set.empty)
  in
  Set.diff candidates excluded

let workerName name index = name ^ "$consume" ^ string_of_int index

let plan registry functions =
  let empty = { targets = Map.empty; contracts = Map.empty; workers = [] } in
  let add original worker consumedIndex contract plan =
    {
      plan with
      targets = Map.add original { worker; consumedIndex } plan.targets;
      contracts = Map.add worker contract plan.contracts;
    }
  in
  (* A different compilation unit must have published this exact generated
     identity and its final type. A borrowed entry alone implies nothing. *)
  let externalEntry target plan =
    match Map.tryFind target registry with
    | Some (name, typ) -> (
        match signature typ with
        | None -> plan
        | Some (consumedIndex, contract) ->
            let name = workerName name consumedIndex in
            let id = AST.generatedFunctionId name in
            if Map.tryFind id registry = Some (name, typ) then
              add target id consumedIndex contract plan
            else plan)
    | None -> plan
  in
  let calls (func : S.functionDef) f state =
    S.LabelMap.fold
      (fun _ block state ->
        List.fold_left
          (fun state (_, op) ->
            match op with
            | A.Call (target, args) -> f args target state
            | _ -> state)
          state block.S.operations)
      func.S.blocks state
  in
  let initial =
    List.fold_left
      (fun plan func ->
        calls func (fun _ target plan -> externalEntry target plan) plan)
      empty functions
  in
  let candidates =
    List.filter_map
      (fun (func : S.functionDef) ->
        match (func.S.typedParams, Map.tryFind func.S.id registry) with
        | params, Some (_, typ) when func.S.returnOwnership = A.OwnedReturn ->
            Option.bind (signature typ) (fun (consumedIndex, contract) ->
                match List.nth_opt params consumedIndex with
                | Some param when Set.mem param.A.id (directUses func) ->
                    Some (func, param.A.id, consumedIndex, contract)
                | _ -> None)
        | _ -> None)
      functions
  in
  let rec propagate plan =
    let next =
      List.fold_left
        (fun plan ((func : S.functionDef), input, consumedIndex, contract) ->
          let feedsUpdate args target found =
            if found then true
            else
              let index =
                match Map.tryFind target plan.targets with
                | Some { consumedIndex; _ } -> Some consumedIndex
                | None -> (
                    match Map.tryFind target registry with
                    | Some
                        ( ( "Darklang.Stdlib.List.__setAtHelper_i64"
                          | "Darklang.Stdlib.List.__digitsSetAt_i64" ),
                          _ ) ->
                        Some 0
                    | Some (name, AST.TFunction (head :: _, result))
                      when head = result && eligibleCollection head
                           && String.starts_with
                                ~prefix:"Darklang.Stdlib.Dict.__setHelper_" name
                      ->
                        Some 0
                    | _ -> None)
              in
              Option.bind index (List.nth_opt args) = Some (A.Var input)
          in
          if
            Map.containsKey func.S.id plan.targets
            || not (calls func feedsUpdate false)
          then plan
          else
            let name = workerName func.S.name consumedIndex in
            let id = AST.generatedFunctionId name in
            let worker = { func with S.id; name } in
            let plan = add func.S.id id consumedIndex contract plan in
            { plan with workers = (func.S.id, input, worker) :: plan.workers })
        plan candidates
    in
    if Map.count next.targets = Map.count plan.targets then next
    else propagate next
  in
  propagate initial
