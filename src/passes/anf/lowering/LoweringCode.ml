(* LoweringCode.ml - Compose checked lowering operations and their continuations. *)
[@@@warning "-4"]

module A = ANF

(* A fragment supplies its current operation to the lowering consumer.
   Continuations can be substituted before any blocks are assigned labels. *)
type t = { emit : 'a. 'a handlers -> 'a }

and 'a handlers = {
  let_ : A.tempId * A.cExpr * t -> 'a;
  return : A.atom -> 'a;
  jump : A.tempId * A.atom -> 'a;
  branch : A.atom * t * t -> 'a;
  join : A.typedParam * t * t -> 'a;
}

type definition = {
  id : AST.functionId;
  name : string;
  typedParams : A.typedParam list;
  returnType : AST.semanticType;
  returnOwnership : A.returnOwnership;
  body : t;
}

let emit handlers fragment = fragment.emit handlers
let let_ binding = { emit = (fun handlers -> handlers.let_ binding) }
let return atom = { emit = (fun handlers -> handlers.return atom) }
let jump edge = { emit = (fun handlers -> handlers.jump edge) }
let branch condition = { emit = (fun handlers -> handlers.branch condition) }
let join continuation = { emit = (fun handlers -> handlers.join continuation) }
let isSupportedJoinArgumentType = function
  | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8 | AST.TUInt16
  | AST.TUInt32 | AST.TUInt64 | AST.TBool | AST.TDateTime | AST.TUnit
  | AST.TInternalRawPtr | AST.TString | AST.TSum _ | AST.TTuple _
  | AST.TRecord _ | AST.TInt | AST.TInt128 | AST.TUInt128 | AST.TFloat64
  | AST.TChar | AST.TBlob | AST.TList _ | AST.TDict _ | AST.TFunction _ ->
      true
  | _ -> false

let mapReturns ~includeErrors fragment continuation =
  let rec map fragment =
    {
      emit =
        (fun handlers ->
          emit
            {
              let_ =
                (fun (id, op, rest) ->
                  let rest =
                    match op with
                    | A.RuntimeError _ when not includeErrors -> rest
                    | _ -> map rest
                  in
                  handlers.let_ (id, op, rest));
              return = (fun atom -> emit handlers (continuation atom));
              jump = handlers.jump;
              branch =
                (fun (atom, yes, no) -> handlers.branch (atom, map yes, map no));
              join =
                (fun (param, body, entry) ->
                  handlers.join (param, map body, map entry));
            }
            fragment);
    }
  in
  map fragment

let bindReturns fragment continuation =
  mapReturns ~includeErrors:false fragment continuation

let wrapBindings bindings expression =
  List.fold_right
    (fun (id, value) rest -> let_ (id, value, rest))
    bindings expression

let returnsToTypedJumps target typ fragment gen =
  (* The SSA builder freshens each emission of this typed boundary. The
     fragment can be shared across the distinct return paths. *)
  let typed, next = A.freshVar gen in
  ( mapReturns ~includeErrors:true fragment (fun value ->
        let_ (typed, A.TypedAtom (value, typ), jump (target, A.Var typed))),
    next )

let rec jumpsTo target fragment =
  emit
    {
      let_ = (fun (_, _, rest) -> jumpsTo target rest);
      return = (fun _ -> 0);
      jump = (fun (id, _) -> if id = target then 1 else 0);
      branch = (fun (_, yes, no) -> jumpsTo target yes + jumpsTo target no);
      join =
        (fun (_, body, entry) -> jumpsTo target body + jumpsTo target entry);
    }
    fragment

let rec replaceJumps target replacement fragment =
  {
    emit =
      (fun handlers ->
        emit
          {
            let_ =
              (fun (id, op, rest) ->
                handlers.let_ (id, op, replaceJumps target replacement rest));
            return = handlers.return;
            jump =
              (fun ((id, _) as edge) ->
                if id = target then emit handlers replacement
                else handlers.jump edge);
            branch =
              (fun (atom, yes, no) ->
                handlers.branch
                  ( atom,
                    replaceJumps target replacement yes,
                    replaceJumps target replacement no ));
            join =
              (fun (param, body, entry) ->
                handlers.join
                  ( param,
                    replaceJumps target replacement body,
                    replaceJumps target replacement entry ));
          }
          fragment);
  }

let isSmall limit fragment =
  let rec remaining budget fragment =
    if budget <= 0 then 0
    else
      emit
        {
          let_ = (fun (_, _, rest) -> remaining (budget - 1) rest);
          return = (fun _ -> budget - 1);
          jump = (fun _ -> budget - 1);
          branch =
            (fun (_, yes, no) -> remaining (remaining (budget - 1) yes) no);
          join =
            (fun (_, body, entry) ->
              remaining (remaining (budget - 1) body) entry);
        }
        fragment
  in
  remaining limit fragment > 0
