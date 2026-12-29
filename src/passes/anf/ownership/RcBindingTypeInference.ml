(* RcBindingTypeInference.ml - Recover source binding types before SSA freshening. *)
[@@@warning "-4"]

module A = ANF
module F = RcTypeFacts
module R = RcReturnAnalysis
module S = RcShapePlanning

let tryItem index values = if index < 0 then None else List.nth_opt values index

(*
   Recover a binding's type without relying on ownership rewrites. Some raw
   projections carry their concrete type only at the next use site.
*)
type use =
  | Binding of A.tempId * A.cExpr * (unit -> use)
  | Condition of A.atom
  | Stop

let inferFromUse ctx tempId cexpr bodyInfo =
  let (A.TempId index) = tempId in
  let rec inferAliasedVarTypeFromUse aliased next =
    let inferFromCall func args =
      match FunctionIdMap.tryFind func ctx.F.funcReg with
      | Some (_, AST.TFunction (params, _)) ->
          List.find_map
            (fun (index, atom) ->
              match (atom, tryItem index params) with
              | A.Var id, Some typ when id = aliased -> Some typ
              | _ -> None)
            (List.mapi (fun index atom -> (index, atom)) args)
      | _ -> None
    in
    match next with
    | Binding (_, A.RawSlotInit (_, _, A.Var value, typ), _)
      when value = aliased ->
        Some typ
    | Binding (_, A.Call (func, args), _)
    | Binding (_, A.BorrowedCall (func, args), _)
    | Binding (_, A.TailCall (func, args), _) ->
        inferFromCall func args
    | Binding (id, A.Atom (A.Var source), body) when source = aliased ->
        inferAliasedVarTypeFromUse id (body ())
    | Binding (id, A.TypedAtom (A.Var source, typ), body)
      when source = aliased ->
        if S.shapeNeedsManagedAliasRootPreservation ctx typ then Some typ
        else inferAliasedVarTypeFromUse id (body ())
    | Condition (A.Var id) when id = aliased -> Some AST.TBool
    | _ -> None
  in
  match F.inferCExprType ctx cexpr with
  | Some typ -> (
      let aliasType =
        match bodyInfo with
        | Binding (_, A.TypedAtom (A.Var source, typ), _) when source = tempId
          ->
            Some typ
        | Binding (id, A.Atom (A.Var source), body) when source = tempId ->
            inferAliasedVarTypeFromUse id (body ())
        | _ -> None
      in
      match aliasType with
      | Some alias
        when S.shapeNeedsManagedAliasRootPreservation ctx alias
             && not (S.shapeNeedsManagedAliasRootPreservation ctx typ) ->
          alias
      | _ -> typ)
  | None -> (
      let rawType = AST.TVar ("raw_get_" ^ string_of_int index) in
      match (cexpr, bodyInfo) with
      | A.TupleGet _, Binding (_, A.TypedAtom (A.Var source, typ), _)
        when source = tempId ->
          typ
      | A.RawGet (_, _, None), Binding (_, A.TypedAtom (A.Var source, typ), _)
        when source = tempId ->
          typ
      | A.RawGet (_, _, None), Binding (id, A.Atom (A.Var source), body)
        when source = tempId ->
          Option.value ~default:rawType (inferAliasedVarTypeFromUse id (body ()))
      | A.RawGet (_, _, None), _ -> rawType
      | _ -> AST.TVar ("inferred_" ^ string_of_int index))

let inferBindingType ctx id operation body =
  let rec use = function
    | R.RLet (id, operation, rest, _) -> Binding (id, operation, fun () -> use rest)
    | R.RIf (condition, _, _, _) -> Condition condition
    | _ -> Stop
  in
  inferFromUse ctx id operation (use body)
