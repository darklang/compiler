(* TraitResolution.ml - Deterministic static trait selection and recursive obligations. *)
[@@@warning "-4"]

module T = TraitCatalog
module M = StringOrder.Map

let bind = Result.bind

let substitute substitution (name, args) =
  (name, List.map (Types.applySubst substitution) args)

let matchArguments patterns actuals =
  if List.length patterns <> List.length actuals then None
  else
    match Unification.matchTypes (AST.TTuple patterns) (AST.TTuple actuals) with
    | Error _ -> None
    | Ok bindings ->
        let result =
          List.fold_left
            (fun result (name, typ) ->
              Option.bind result (fun substitution ->
                  match M.find_opt name substitution with
                  | None -> Some (M.add name typ substitution)
                  | Some existing when existing = typ -> Some substitution
                  | Some _ -> None))
            (Some M.empty) bindings
        in
        Option.bind result (fun substitution ->
            if List.map (Types.applySubst substitution) patterns = actuals then
              Some substitution
            else None)

let rec candidates catalog available stack ((traitName, args) as obligation) =
  if List.mem obligation stack then
    Error ("Cyclic trait obligation '" ^ traitName ^ "'")
  else
    let stack = obligation :: stack in
    let matches =
      M.bindings catalog.T.implementations
      |> List.filter_map (fun (_, (implementation : T.implementation)) ->
          if implementation.T.traitName <> traitName then None
          else
            Option.map
              (fun substitution -> (implementation, substitution))
              (matchArguments implementation.T.typeArgs args))
    in
    let applicable =
      List.fold_left
        (fun result (implementation, substitution) ->
          bind result (fun (accepted, rejected) ->
              let check =
                List.fold_left
                  (fun result bound ->
                    bind result (fun () ->
                        let obligation = substitute substitution bound in
                        if List.mem obligation available then Ok ()
                        else satisfy catalog available stack obligation))
                  (Ok ()) implementation.T.bounds
              in
              match check with
              | Ok () ->
                  Ok ((implementation, substitution) :: accepted, rejected)
              | Error error -> Ok (accepted, error :: rejected)))
        (Ok ([], []))
        matches
    in
    bind applicable (fun (accepted, rejected) ->
        let specific =
          List.filter
            (fun ((implementation : T.implementation), _) ->
              match implementation.T.typeArgs with
              | AST.TVar _ :: _ -> false
              | _ -> true)
            accepted
        in
        let accepted = if specific = [] then accepted else specific in
        match accepted with
        | [] -> (
            match rejected with
            | error :: _
              when String.starts_with ~prefix:"Cyclic trait obligation" error ->
                Error error
            | _ ->
                Error
                  ("No implementation of trait '" ^ traitName ^ "' for "
                  ^ String.concat ", "
                      (List.map CheckingDiagnostics.typeToString args)))
        | [ candidate ] -> Ok candidate
        | _ ->
            Error
              ("Ambiguous implementation of trait '" ^ traitName ^ "': "
              ^ String.concat ", "
                  (List.map
                     (fun ((implementation : T.implementation), _) ->
                       implementation.T.identity)
                     accepted)))

and satisfy catalog available stack obligation =
  Result.map (fun _ -> ()) (candidates catalog available stack obligation)

let check catalog available obligation =
  if List.mem obligation available then Ok ()
  else satisfy catalog available [] obligation

let checkBounds catalog available substitution bounds =
  List.fold_left
    (fun result obligation ->
      bind result (fun () ->
          check catalog available (substitute substitution obligation)))
    (Ok ()) bounds

let savedTypeArguments (saved : T.savedMethod) types =
  let open T in
  let call = saved.call in
  let context =
    call.HostedTraitCalls.caller ^ ": " ^ call.HostedTraitCalls.methodName ^ " (" ^ call.HostedTraitCalls.target.HostedTraitCalls.hash ^ ")"
  in
  let fail message = Error ("Trait method signature mismatch: " ^ context ^ ": " ^ message) in
  let expected = saved.expected and target = saved.target in
  if List.length expected.typeParams <> List.length types then
    fail "type argument count mismatch"
  else
    let expectedSubstitution = M.of_list (List.combine expected.typeParams types) in
    let parameters = List.map (Types.applySubst expectedSubstitution) expected.parameters in
    let return = Types.applySubst expectedSubstitution expected.return in
    match
      Unification.inferTypeArgs target.typeParams target.parameters parameters
        (Some target.return) (Some return)
    with
    | Error error -> fail error
    | Ok inferred ->
        let substitution = M.of_list (List.combine target.typeParams inferred) in
        if List.map (Types.applySubst substitution) target.parameters <> parameters
           || Types.applySubst substitution target.return <> return
        then fail "the saved function has a different parameter or return type"
        else Ok inferred

let savedBounds catalog name =
  Option.value ~default:[] (M.find_opt name catalog.T.savedBounds)

let unsavedBounds catalog name bounds =
  let recorded = savedBounds catalog name in
  List.filter
    (fun obligation ->
      not
        (List.exists
           (fun (bound : T.savedBound) ->
             bound.T.complete && bound.T.obligation = obligation)
           recorded))
    bounds

let functionBounds catalog available name types =
  match M.find_opt name catalog.T.functionBounds with
  | None -> Ok ()
  | Some (params, bounds) ->
      if List.length params <> List.length types then
        Error "Trait-bound type argument count mismatch"
      else
        let substitution = M.of_list (List.combine params types) in
        let recorded = savedBounds catalog name in
        let checked =
          List.fold_left
            (fun result (bound : T.savedBound) ->
              bind result (fun () ->
                  let _, args = substitute substitution bound.T.obligation in
                  List.fold_left
                    (fun result (method_ : T.savedMethod) ->
                      bind result (fun () ->
                          let methodArgs =
                            List.filteri
                              (fun index _ -> index >= List.length args)
                              method_.T.expected.T.typeParams
                            |> List.map (fun param -> AST.TVar param)
                          in
                          Result.map
                            (fun _ -> ())
                            (savedTypeArguments method_ (args @ methodArgs))))
                    (Ok ()) bound.T.methods))
            (Ok ()) recorded
        in
        bind checked (fun () ->
            checkBounds catalog available substitution
              (unsavedBounds catalog name bounds))

let selectSaved catalog (saved : T.savedMethod) types =
  bind (savedTypeArguments saved types) (fun inferred ->
      let target = saved.T.call.HostedTraitCalls.targetName in
      bind (functionBounds catalog [] target inferred) (fun () ->
          Ok (target, inferred)))

let rec select catalog (dispatch : T.dispatch) types =
  match dispatch.T.saved with
  | Some saved -> selectSaved catalog saved types
  | None -> selectInCatalog catalog dispatch types

and selectInCatalog catalog (dispatch : T.dispatch) types =
  if List.length types < dispatch.T.arity then
    Error "Trait method type argument count mismatch"
  else
    let rec split count reversed remaining =
      if count = 0 then (List.rev reversed, remaining)
      else
        match remaining with
        | head :: tail -> split (count - 1) (head :: reversed) tail
        | [] -> Crash.crash "Checked trait method argument arity changed"
    in
    let args, methodArgs = split dispatch.T.arity [] types in
    if List.exists Unification.containsTVar args then
      Error ("Unresolved trait obligation '" ^ dispatch.T.traitName ^ "'")
    else
      bind
        (candidates catalog [] [] (dispatch.T.traitName, args))
        (fun (implementation, substitution) ->
          match M.find_opt dispatch.T.methodName implementation.T.methods with
          | None -> Crash.crash "Validated trait implementation lost a method"
          | Some target ->
              if List.length methodArgs <> List.length target.T.methodParams
              then Error "Trait method generic argument count mismatch"
              else
                let substitution =
                  List.fold_left2
                    (fun subst param typ -> M.add param typ subst)
                    substitution target.T.methodParams methodArgs
                in
                let parameters =
                  List.map (Types.applySubst substitution) target.T.typeArgs
                in
                let permitted =
                  List.fold_left
                    (fun vars typ -> Types.collectTypeVarsInType typ vars)
                    [] methodArgs
                in
                let remaining =
                  List.fold_left
                    (fun vars typ -> Types.collectTypeVarsInType typ vars)
                    [] parameters
                in
                if
                  List.exists
                    (fun var -> not (List.mem var permitted))
                    remaining
                then Error "Unresolved implementation type arguments"
                else Ok (target.T.name, parameters))

let rec checkType catalog available typ =
  if M.is_empty catalog.T.typeBounds then Ok ()
  else
    let many types =
      List.fold_left
        (fun result typ ->
          bind result (fun () -> checkType catalog available typ))
        (Ok ()) types
    in
    match typ with
    | AST.TRecord (name, args) | AST.TSum (name, args) ->
        bind (many args) (fun () ->
            match M.find_opt name catalog.T.typeBounds with
            | None -> Ok ()
            | Some (params, bounds) ->
                if List.length params <> List.length args then
                  Error "Bounded type argument count mismatch"
                else
                  checkBounds catalog available
                    (M.of_list (List.combine params args))
                    bounds)
    | AST.TList inner | AST.TStream inner -> checkType catalog available inner
    | AST.TTuple types -> many types
    | AST.TDict (key, value) -> many [ key; value ]
    | AST.TFunction (parameters, result) -> many (result :: parameters)
    | _ -> Ok ()
