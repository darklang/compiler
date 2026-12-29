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
