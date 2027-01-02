(* CheckedExpressionMap.ml - Bottom-up rewrite of checked expressions in source order. *)
[@@@warning "-4-42"]

module C = CheckedAST

let mapFold operation state values =
  let reversed, final =
    List.fold_left
      (fun (reversed, state) value ->
        let mapped, next = operation state value in
        (mapped :: reversed, next))
      ([], state) values
  in
  (List.rev reversed, final)

let rec mapExpr rewrite state expr =
  let mapList values state = mapFold (mapExpr rewrite) state values in
  let mapNonEmpty values state =
    let values, next = mapList (NonEmptyList.toList values) state in
    (NonEmptyList.fromList values, next)
  in
  let mapPair first second state =
    let first, afterFirst = mapExpr rewrite state first in
    let second, next = mapExpr rewrite afterFirst second in
    (first, second, next)
  in
  let mapped, next =
    match expr with
    | C.PendingIntegerLiteral _ | C.UnitLiteral | C.Int64Literal _
    | C.Int128Literal _ | C.BigIntLiteral _ | C.Int8Literal _ | C.Int16Literal _
    | C.Int32Literal _ | C.UInt8Literal _ | C.UInt16Literal _
    | C.UInt32Literal _ | C.UInt64Literal _ | C.UInt128Literal _
    | C.BoolLiteral _ | C.StringLiteral _ | C.CharLiteral _ | C.FloatLiteral _
    | C.BlobLiteral _ | C.Local _ | C.FuncRef _ | C.GenericFuncRef _
    | C.RuntimeError _ ->
        (expr, state)
    | C.InterpolatedString parts ->
        let parts, next =
          mapFold
            (fun current part ->
              match part with
              | C.StringText _ -> (part, current)
              | C.StringExpr value ->
                  let value, next = mapExpr rewrite current value in
                  (C.StringExpr value, next))
            state parts
        in
        (C.InterpolatedString parts, next)
    | C.BinOp (op, left, right) ->
        let left, right, next = mapPair left right state in
        (C.BinOp (op, left, right), next)
    | C.ReturnScope (target, typ, value) ->
        let value, next = mapExpr rewrite state value in
        (C.ReturnScope (target, typ, value), next)
    | C.EarlyReturn (target, value) ->
        let value, next = mapExpr rewrite state value in
        (C.EarlyReturn (target, value), next)
    | C.UnaryOp (op, value) ->
        let value, next = mapExpr rewrite state value in
        (C.UnaryOp (op, value), next)
    | C.Let (pattern, value, body) ->
        let value, body, next = mapPair value body state in
        (C.Let (pattern, value, body), next)
    | C.RecursiveLet (recursion, value, body) ->
        let value, body, next = mapPair value body state in
        (C.RecursiveLet (recursion, value, body), next)
    | C.If (condition, yes, no) ->
        let condition, afterCondition = mapExpr rewrite state condition in
        let yes, no, next = mapPair yes no afterCondition in
        (C.If (condition, yes, no), next)
    | C.Sequence (first, second) ->
        let first, second, next = mapPair first second state in
        (C.Sequence (first, second), next)
    | C.Call (target, arguments) ->
        let arguments, next = mapNonEmpty arguments state in
        (C.Call (target, arguments), next)
    | C.TypeApp (target, types, arguments) ->
        let arguments, next = mapNonEmpty arguments state in
        (C.TypeApp (target, types, arguments), next)
    | C.TupleLiteral values ->
        let values, next = mapList (C.tupleElementsToList values) state in
        (C.TupleLiteral (C.tupleElementsOfList values), next)
    | C.TupleAccess (value, index) ->
        let value, next = mapExpr rewrite state value in
        (C.TupleAccess (value, index), next)
    | C.DictLiteral (keyType, valueType, entries) ->
        let entries, next =
          mapFold
            (fun current (key, value) ->
              let key, value, next = mapPair key value current in
              ((key, value), next))
            state entries
        in
        (C.DictLiteral (keyType, valueType, entries), next)
    | C.RecordLiteral (reference, fields) ->
        let fields, next =
          C.mapFoldRecordFields (mapExpr rewrite) state fields
        in
        (C.RecordLiteral (reference, fields), next)
    | C.RecordUpdate (record, fields) ->
        let record, afterRecord = mapExpr rewrite state record in
        let fields, next =
          mapFold
            (fun current (field, value) ->
              let value, next = mapExpr rewrite current value in
              ((field, value), next))
            afterRecord fields
        in
        (C.RecordUpdate (record, fields), next)
    | C.RecordAccess (record, field) ->
        let record, next = mapExpr rewrite state record in
        (C.RecordAccess (record, field), next)
    | C.Constructor (reference, fields) ->
        let fields, next = mapList fields state in
        (C.Constructor (reference, fields), next)
    | C.Match (value, cases) ->
        let value, afterValue = mapExpr rewrite state value in
        let cases, next =
          mapFold
            (fun current (case : C.matchCase) ->
              let guard, afterGuard =
                match case.C.guard with
                | None -> (None, current)
                | Some guard ->
                    let guard, next = mapExpr rewrite current guard in
                    (Some guard, next)
              in
              let body, next = mapExpr rewrite afterGuard case.C.body in
              ({ case with C.guard; body }, next))
            afterValue
            (NonEmptyList.toList cases)
        in
        (C.Match (value, NonEmptyList.fromList cases), next)
    | C.ListLiteral values ->
        let values, next = mapList values state in
        (C.ListLiteral values, next)
    | C.Lambda (parameters, annotation, body) ->
        let body, next = mapExpr rewrite state body in
        (C.Lambda (parameters, annotation, body), next)
    | C.Apply (functionValue, arguments)
    | C.IndirectApply (functionValue, arguments) -> (
        let functionValue, afterFunction =
          mapExpr rewrite state functionValue
        in
        let arguments, next = mapNonEmpty arguments afterFunction in
        match expr with
        | C.Apply _ -> (C.Apply (functionValue, arguments), next)
        | _ -> (C.IndirectApply (functionValue, arguments), next))
    | C.Closure (target, captures) ->
        let captures, next = mapList captures state in
        (C.Closure (target, captures), next)
    | C.BoundaryRender (renderer, value) ->
        let value, next = mapExpr rewrite state value in
        (C.BoundaryRender (renderer, value), next)
  in
  rewrite next mapped

let inlineArgument binding value body =
  let module B = ClosureAnalysis.BindingSet in
  let independent x =
    not (B.mem binding (ClosureAnalysis.freeVars x B.empty))
  in
  (* Only cross inert reads. A later argument may refer to this binding even
     through a nested closure, in which case the original allocation must stay. *)
  let rec replace = function
    | [] -> None
    | C.Local id :: rest when id = binding ->
        if List.for_all independent rest then Some (value :: rest) else None
    | ((C.Local _ | C.Int64Literal _ | C.BoolLiteral _) as x) :: rest ->
        Option.map (fun xs -> x :: xs) (replace rest)
    | _ -> None
  in
  let args xs =
    Option.map NonEmptyList.fromList (replace (NonEmptyList.toList xs))
  in
  match body with
  | C.Call (id, xs) -> Option.map (fun xs -> C.Call (id, xs)) (args xs)
  | C.TypeApp (id, types, xs) ->
      Option.map (fun xs -> C.TypeApp (id, types, xs)) (args xs)
  | _ -> None
