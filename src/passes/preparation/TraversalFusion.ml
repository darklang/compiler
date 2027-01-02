(* TraversalFusion.ml - Select generic kernels while both call signatures are visible. *)
[@@@warning "-4"]

module C = CheckedAST
module N = NonEmptyList
module B = ClosureAnalysis.BindingSet

let ( let* ) = Option.bind
let uses id expr = B.mem id (ClosureAnalysis.freeVars expr B.empty)

(* A value moved under a new lambda must not contain a return to the
   surrounding function. Restrict its syntax to ordinary value computations. *)
let rec movable = function
  | C.Local _ | C.Int64Literal _ | C.BoolLiteral _ | C.StringLiteral _
  | C.FloatLiteral _ ->
      true
  | C.BinOp (_, x, y) -> movable x && movable y
  | C.UnaryOp (_, x) | C.RecordAccess (x, _) -> movable x
  | C.Call (_, args) | C.TypeApp (_, _, args) ->
      List.for_all movable (N.toList args)
  | _ -> false

let plan symbols expr =
  let named id name = C.functionName id symbols = Some name in
  let kernel name types args =
    let* id = C.tryFindFunctionId name symbols in
    Some (C.TypeApp (id, types, N.fromList args))
  in
  let fold source types initial callback =
    match (source, types) with
    | C.Call (id, { N.head = value; tail = [ separator ] }), [ _; state ]
      when named id "Darklang.Stdlib.String.split" ->
        kernel "Darklang.Stdlib.String.__foldSplit" [ state ]
          [ value; separator; initial; callback ]
    | C.TypeApp (id, _, { N.head = list; tail = [] }), [ _; _ ]
      when named id "Darklang.Stdlib.List.reverse" ->
        kernel "Darklang.Stdlib.List.__foldReverse" types
          [ list; initial; callback ]
    | _ -> None
  in
  (* Look through single-use aliases and seeds, innermost first. An
     intervening computation that cannot remain in order stops fusion. *)
  let rec consumer = function
    | C.Let (C.LPVariable id, value, body) ->
        let* body = consumer body in
        CheckedExpressionMap.inlineArgument id value body
    | C.TypeApp (id, _, _) as body when named id "Darklang.Stdlib.List.fold" ->
        Some body
    | _ -> None
  in
  match expr with
  | C.TypeApp (id, types, { N.head = source; tail = [ initial; callback ] })
    when named id "Darklang.Stdlib.List.fold" ->
      fold source types initial callback
  | C.Let
      (C.LPVariable _, (C.Call (producer, _) | C.TypeApp (producer, _, _)), _)
    when named producer "Darklang.Stdlib.String.split"
         || named producer "Darklang.Stdlib.List.reverse" -> (
      match consumer expr with
      | Some
          (C.TypeApp
             (_, types, { N.head = source; tail = [ initial; callback ] })) ->
          fold source types initial callback
      | _ -> None)
  | C.Let
      ( C.LPVariable old,
        C.TypeApp
          ( default,
            _,
            {
              N.head =
                C.TypeApp
                  (get, _, { N.head = C.Local dict; tail = [ C.Local key ] });
              tail = [ fallback ];
            } ),
        C.TypeApp
          ( set,
            ([ keyType; valueType ] as types),
            { N.head = C.Local destination; tail = [ C.Local index; value ] } )
      )
    when destination = dict && key = index
         && named get "Darklang.Stdlib.Dict.get"
         && named default "Darklang.Stdlib.Option.withDefault"
         && named set "Darklang.Stdlib.Dict.set"
         && (match C.semanticType keyType with
           | AST.TString | AST.TInt64 | AST.TBool -> true
           | _ -> false)
         (* Path copying can cost more than a second walk when replacing a
            managed payload through a consuming call. Keep that opportunity. *)
         && (match C.semanticType valueType with
           | AST.TInt64 | AST.TBool | AST.TFloat64 -> true
           | _ -> false)
         && movable value && uses old value ->
      (* These key types require no dynamic validation. The old binding
           becomes the parameter, preserving its identity and every use. *)
      let parameter : C.lambdaParameter =
        { C.pattern = C.LPVariable old; typ = valueType }
      in
      let update = C.Lambda (N.fromList [ parameter ], Some valueType, value) in
      kernel "Darklang.Stdlib.Dict.__modify" types
        [ C.Local dict; C.Local key; fallback; update ]
  | _ -> None

(* Most AST nodes cannot feed a traversal. Avoid creating a planner and
   looking up function names on those nodes during specialization closure. *)
let rewrite symbols expr =
  match expr with
  | C.TypeApp (_, _, { N.head = C.Call _ | C.TypeApp _; tail = [ _; _ ] })
  | C.Let
      ( C.LPVariable _,
        (C.Call _ | C.TypeApp _),
        (C.TypeApp (_, _, { N.tail = [ _; _ ]; _ }) | C.Let _) ) ->
      Option.value ~default:expr (plan symbols expr)
  | _ -> expr
