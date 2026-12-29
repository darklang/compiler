(* RcSSAListCalls.ml - Infer demand for a consuming list entry on final SSA. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module Set = RcValueFacts.TempSet
module O = OwnedIR
module Map = FunctionIdMap

type plan = {
  targets : AST.functionId Map.t;
  contracts : O.callSignature Map.t;
  workers : (AST.functionId * A.tempId * S.functionDef) list;
}

let listType = AST.TList AST.TInt64

let signature : AST.semanticType -> O.callSignature option = function
  | AST.TFunction (head :: rest, result)
    when head = listType
         && List.for_all (( = ) AST.TInt64) rest
         && (result = listType
            || result
               = AST.TSum
                   ( "Darklang.Stdlib.Result.Result",
                     [
                       listType; AST.TSum ("Darklang.Stdlib.List.IndexError", []);
                     ] )) ->
      Some
        {
          O.parameters =
            O.ConsumedCallParameter
            :: List.map (fun _ -> O.UnmanagedCallParameter) rest;
          result = O.ProducedCallResult;
        }
  | _ -> None

(* Only a parameter or a directly produced list can fund a transfer. For
   these roots, only ordinary calls and returns may use their reference. *)
let directUses (func : S.functionDef) =
  let add id set =
    if RcTypeFacts.TempMap.find_opt id func.S.freshValueTypes = Some listType
    then Set.add id set
    else set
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

let workerName name = name ^ "$consume0"

let plan registry functions =
  let empty = { targets = Map.empty; contracts = Map.empty; workers = [] } in
  let add original worker contract plan =
    {
      plan with
      targets = Map.add original worker plan.targets;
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
        | Some contract ->
            let name = workerName name in
            let id = AST.generatedFunctionId name in
            if Map.tryFind id registry = Some (name, typ) then
              add target id contract plan
            else plan)
    | None -> plan
  in
  let calls (func : S.functionDef) f state =
    S.LabelMap.fold
      (fun _ block state ->
        List.fold_left
          (fun state (_, op) ->
            match op with
            | A.Call (target, A.Var source :: _) -> f source target state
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
        | param :: _, Some (_, typ) when func.S.returnOwnership = A.OwnedReturn
          ->
            Option.bind (signature typ) (fun contract ->
                if Set.mem param.A.id (directUses func) then
                  Some (func, param.A.id, contract)
                else None)
        | _ -> None)
      functions
  in
  let rec propagate plan =
    let next =
      List.fold_left
        (fun plan ((func : S.functionDef), input, contract) ->
          let feedsUpdate source target found =
            found
            || source = input
               && (Map.containsKey target plan.targets
                  ||
                  match Map.tryFind target registry with
                  | Some
                      ( ( "Darklang.Stdlib.List.__setAtHelper_i64"
                        | "Darklang.Stdlib.List.__digitsSetAt_i64" ),
                        _ ) ->
                      true
                  | _ -> false)
          in
          if
            Map.containsKey func.S.id plan.targets
            || not (calls func feedsUpdate false)
          then plan
          else
            let name = workerName func.S.name in
            let id = AST.generatedFunctionId name in
            let worker = { func with S.id; name } in
            let plan = add func.S.id id contract plan in
            { plan with workers = (func.S.id, input, worker) :: plan.workers })
        plan candidates
    in
    if Map.count next.targets = Map.count plan.targets then next
    else propagate next
  in
  propagate initial
