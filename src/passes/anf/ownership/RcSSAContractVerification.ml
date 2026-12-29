(* RcSSAContractVerification.ml - Check lowered SSA signatures and direct calls against ownership contracts. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF

let ( let* ) = Result.bind

let verify ctx (contracts : OwnedIR.callSignature FunctionIdMap.t) functions =
  let managed typ =
    MemoryPlanning.rcShapeNeedsOwnedScopeRelease
      (RcShapePlanning.rcShapeForType ctx typ)
  in
  let parameterMatches typ = function
    | OwnedIR.UnmanagedCallParameter -> not (managed typ)
    | OwnedIR.BorrowedCallParameter | OwnedIR.ConsumedCallParameter
    | OwnedIR.UniqueCallParameter ->
        managed typ
  in
  let resultMatches typ = function
    | OwnedIR.UnmanagedCallResult -> not (managed typ)
    | OwnedIR.BorrowedCallResult _ | OwnedIR.ProducedCallResult
    | OwnedIR.UniqueProducedCallResult ->
        managed typ
  in
  let verifyFunction (func : S.functionDef) (contract : OwnedIR.callSignature) =
    if List.length func.S.typedParams <> List.length contract.OwnedIR.parameters
    then Error ("Ownership contract parameter count changed for " ^ func.S.name)
    else if
      List.exists2
        (fun param ownership -> not (parameterMatches param.A.typ ownership))
        func.S.typedParams contract.OwnedIR.parameters
    then
      Error
        ("Ownership contract parameter representation changed for "
       ^ func.S.name)
    else if not (resultMatches func.S.returnType contract.OwnedIR.result) then
      Error
        ("Ownership contract result representation changed for " ^ func.S.name)
    else
      match contract.OwnedIR.result with
      | OwnedIR.BorrowedCallResult index
        when index < 0 || index >= List.length contract.OwnedIR.parameters ->
          Error
            ("Ownership contract borrowed result index changed for "
           ^ func.S.name)
      | _ -> Ok ()
  in
  let verifyBlock owner (block : S.block) =
    let rec check = function
      | [] -> Ok ()
      | ( _,
          ( A.Call (target, args)
          | A.BorrowedCall (target, args)
          | A.TailCall (target, args) ) )
        :: rest -> (
          match FunctionIdMap.tryFind target contracts with
          | Some contract
            when List.length args <> List.length contract.OwnedIR.parameters ->
              Error ("Ownership call arity changed in " ^ owner)
          | _ -> check rest)
      | _ :: rest -> check rest
    in
    check block.S.operations
  in
  if FunctionIdMap.isEmpty contracts then Ok ()
  else
    List.fold_left
      (fun result (func : S.functionDef) ->
        let* () = result in
        let* () =
          match FunctionIdMap.tryFind func.S.id contracts with
          | Some contract -> verifyFunction func contract
          | None -> Ok ()
        in
        S.LabelMap.fold
          (fun _ block result ->
            let* () = result in
            verifyBlock func.S.name block)
          func.S.blocks (Ok ()))
      (Ok ()) functions

module Set = RcValueFacts.TempSet

(* Check just the units crossing the consuming ABI. Discover them from
   emitted calls, then interpret each path forward. Before TCO, a recursive
   transfer is still a call and has exactly the same rules as any other. *)
let verifyTransfers (contracts : OwnedIR.callSignature FunctionIdMap.t)
    (func : S.functionDef) =
  let error reason =
    Error ("Ownership transfer in " ^ func.S.name ^ ": " ^ reason)
  in
  let consumingIndex target =
    match FunctionIdMap.tryFind target contracts with
    | Some { OwnedIR.parameters; result = OwnedIR.ProducedCallResult } ->
        List.find_index (( = ) OwnedIR.ConsumedCallParameter) parameters
    | _ -> None
  in
  let consumedArgument target args =
    Option.bind (consumingIndex target) (List.nth_opt args)
  in
  let* incoming =
    match consumingIndex func.S.id with
    | None -> Ok Set.empty
    | Some index -> (
        match List.nth_opt func.S.typedParams index with
        | Some param -> Ok (Set.singleton param.A.id)
        | None -> error "missing consumed parameter")
  in
  let* tracked =
    S.LabelMap.fold
      (fun _ block result ->
        List.fold_left
          (fun result (_, operation) ->
            let* roots = result in
            match operation with
            | A.Call (target, args) -> (
                match consumingIndex target with
                | None -> Ok roots
                | Some index -> (
                    match List.nth_opt args index with
                    | Some (A.Var source) ->
                        if
                          List.mem (A.Var source)
                            (List.filteri (fun i _ -> i <> index) args)
                        then error "repeated consumed argument"
                        else if
                          not
                            (Option.fold ~none:false
                               ~some:RcSSAConsumingCalls.eligibleCollection
                               (RcTypeFacts.TempMap.find_opt source
                                  func.S.freshValueTypes))
                        then error "wrong consumed argument type"
                        else Ok (Set.add source roots)
                    | _ -> error "missing owned argument"))
            | (A.BorrowedCall (target, _) | A.TailCall (target, _))
              when Option.is_some (consumingIndex target) ->
                error "missing owned argument"
            | _ -> Ok roots)
          result block.S.operations)
      func.S.blocks (Ok incoming)
  in
  if Set.is_empty tracked then Ok ()
  else
    let parameters =
      Set.of_list
        (List.map (fun (p : A.typedParam) -> p.A.id) func.S.typedParams)
    in
    let check balance uses =
      if Set.subset (Set.inter tracked uses) balance then Ok ()
      else error "use without a live owner"
    in
    let execute state (id, operation) =
      let* balance = state in
      match operation with
      | A.RefCountInc (A.Var source, _, _, _) when Set.mem source tracked ->
          if
            Set.mem source parameters
            && (not (Set.mem source incoming))
            && not (Set.mem source balance)
          then Ok (Set.add source balance)
          else error "unexpected duplicate of transferred unit"
      | _ -> (
          let uses = ANFEffects.cexprTempUses operation in
          let* () = check balance uses in
          let* () =
            match operation with
            | A.Call _ | A.RefCountDec _ -> Ok ()
            | _ when Set.disjoint uses tracked -> Ok ()
            | _ -> error "unsupported alias or escape of a transferred unit"
          in
          let balance =
            match operation with
            | A.RefCountDec (A.Var source, _, _, _) -> Set.remove source balance
            | A.Call (target, args) -> (
                match consumedArgument target args with
                | Some (A.Var source) -> Set.remove source balance
                | _ -> balance)
            | _ -> balance
          in
          if not (Set.mem id tracked) then Ok balance
          else
            match operation with
            | A.Call _ -> Ok (Set.add id balance)
            | _ -> error "transfer requires an owned definition")
    in
    let rec walk visited = function
      | [] -> Ok ()
      | (label, balance) :: rest -> (
          match S.LabelMap.find_opt label visited with
          | Some previous ->
              if Set.equal balance previous then walk visited rest
              else error "predecessors disagree on ownership"
          | None -> (
              let visited = S.LabelMap.add label balance visited in
              let* block =
                match S.LabelMap.find_opt label func.S.blocks with
                | Some block -> Ok block
                | None -> error "missing successor"
              in
              let* balance =
                List.fold_left execute (Ok balance) block.S.operations
              in
              let checkAtom atom =
                check balance (ANFEffects.addAtomUse atom Set.empty)
              in
              match block.S.terminator with
              | S.Return value ->
                  let* () = checkAtom value in
                  let remaining =
                    match value with
                    | A.Var source -> Set.remove source balance
                    | _ -> balance
                  in
                  if Set.is_empty remaining then walk visited rest
                  else error "undischarged unit at return"
              | S.Jump (target, args) ->
                  let uses =
                    List.fold_right ANFEffects.addAtomUse args Set.empty
                  in
                  if Set.disjoint uses tracked then
                    walk visited ((target, balance) :: rest)
                  else error "unsupported block argument transfer"
              | S.Branch (condition, yes, no) ->
                  let* () = checkAtom condition in
                  walk visited ((yes, balance) :: (no, balance) :: rest)))
    in
    walk S.LabelMap.empty [ (func.S.entry, incoming) ]
