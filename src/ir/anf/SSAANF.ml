(*
   Lexical joins become block parameters, and their jumps carry the parameter
   value on the edge. ANF may reuse one TempId in sibling branches; construction
   freshens later definitions so each SSA value has one defining site.
   LIR uses these virtual IDs for physical spill and ABI scratch registers.
*)
(* SSAANF.ml - Typed control-flow form for optimized ANF operations. *)
[@@@warning "-4"]

module A = ANF
module F = RcTypeFacts
module M = F.TempMap
module Set = ANFEffects.TempSet
module I = InliningCommon

type label = Label of int

module LabelMap = Map.Make (struct
  type t = label

  let compare (Label left) (Label right) = Int.compare left right
end)

type terminator =
  | Return of A.atom
  | Jump of label * A.atom list
  | Branch of A.atom * label * label

type block = {
  label : label;
  parameters : A.typedParam list;
  operations : (A.tempId * A.cExpr) list;
  terminator : terminator;
}

type functionDef = {
  id : AST.functionId;
  name : string;
  typedParams : A.typedParam list;
  returnType : AST.semanticType;
  returnOwnership : A.returnOwnership;
  entry : label;
  blocks : block LabelMap.t;
  freshValueTypes : AST.semanticType M.t;
  entryRetained : A.tempId list;
      (** Parameters retained once before a self-tail loop: its owned loop
          state. Other entry retains belong to each iteration. *)
}

(* A branch arm can tail-return its result through one or more result
   joins. Follow only aliases and unconditional edges after the definition. *)
let returnsValue blocks block value =
  let matches aliases = function
    | A.Var id -> Set.mem id aliases
    | _ -> false
  in
  let rec follow fuel aliases operations terminator =
    match operations with
    | (id, (A.Atom atom | A.TypedAtom (atom, _))) :: rest ->
        let aliases =
          if matches aliases atom then Set.add id aliases else aliases
        in
        follow fuel aliases rest terminator
    | [] -> (
        match terminator with
        | Return atom -> matches aliases atom
        | Jump (label, args) when fuel > 0 -> (
            match LabelMap.find_opt label blocks with
            | Some target when List.length args = List.length target.parameters ->
                let aliases =
                  List.fold_left2
                    (fun result (param : A.typedParam) arg ->
                      if matches aliases arg then Set.add param.A.id result
                      else Set.remove param.A.id result)
                    aliases target.parameters args
                in
                follow (fuel - 1) aliases target.operations target.terminator
            | _ -> false)
        | _ -> false)
    | _ -> false
  in
  let rec after = function
    | (id, _) :: rest when id = value ->
        follow (LabelMap.cardinal blocks) (Set.singleton value) rest
          block.terminator
    | _ :: rest -> after rest
    | [] -> false
  in
  after block.operations

let freshValueGenerator (func : functionDef) =
  let maximum =
    M.fold
      (fun (A.TempId id) _ maximum -> max id maximum)
      func.freshValueTypes 3999
  in
  A.VarGen (Int32.to_int (Int32.add (Int32.of_int maximum) 1l))

let extendRegistry functions registry =
  List.fold_left
    (fun registry func ->
      (match FunctionIdMap.tryFind func.id registry with
      | Some (name, _) when name <> func.name ->
          Crash.crash ("Conflicting SSA function IDs for " ^ name ^ " and " ^ func.name)
      | None | Some _ -> ());
      let parameters =
        List.map (fun (param : A.typedParam) -> param.A.typ) func.typedParams
      in
      FunctionIdMap.add func.id
        (func.name, AST.TFunction (parameters, func.returnType))
        registry)
    registry functions

type renaming = {
  seen : Set.t;
  next : A.varGen;
  freshTypes : AST.semanticType M.t;
}

let ( let* ) = Result.bind
let intIncrement value = Int32.to_int (Int32.add (Int32.of_int value) 1l)
let tempText (A.TempId id) = "TempId " ^ string_of_int id

let reserved (A.TempId id) =
  id = 1000 || id = 1001 || id = 1002 || id = 2000 || (id >= 3000 && id < 4000)

let define id typ state =
  if (not (Set.mem id state.seen)) && not (reserved id) then
    (id, { state with seen = Set.add id state.seen })
  else
    let fresh, next = A.freshVar state.next in
    ( fresh,
      {
        seen = Set.add fresh state.seen;
        next;
        freshTypes = M.add fresh typ state.freshTypes;
      } )

let renamedId mapping id = Option.value ~default:id (M.find_opt id mapping)

type builder = { nextLabel : int; builtBlocks : block LabelMap.t }

let freshLabel builder =
  ( Label builder.nextLabel,
    { builder with nextLabel = intIncrement builder.nextLabel } )

let finish label parameters operationsRev terminator builder =
  if LabelMap.mem label builder.builtBlocks then
    let (Label id) = label in
    Error ("SSA ANF: block Label " ^ string_of_int id ^ " is defined twice")
  else
    let block =
      { label; parameters; operations = List.rev operationsRev; terminator }
    in
    Ok
      {
        builder with
        builtBlocks = LabelMap.add label block builder.builtBlocks;
      }

let parameters params state =
  List.fold_left
    (fun (mapping, paramsRev, state) (param : A.typedParam) ->
      if reserved param.A.id then
        let fresh, next = A.freshVar state.next in
        ( M.add param.A.id fresh mapping,
          { param with A.id = fresh } :: paramsRev,
          {
            next;
            seen = Set.add fresh state.seen;
            freshTypes = M.add fresh param.A.typ state.freshTypes;
          } )
      else
        ( mapping,
          param :: paramsRev,
          {
            state with
            freshTypes = M.add param.A.id param.A.typ state.freshTypes;
          } ))
    (M.empty, [], state) params

module G = LoweringCode
module T = RcBindingTypeInference

let rec nextUse fragment =
  G.emit
    {
      G.let_ =
        (fun (id, operation, rest) ->
          T.Binding (id, operation, fun () -> nextUse rest));
      return = (fun _ -> T.Stop);
      jump = (fun _ -> T.Stop);
      branch = (fun (condition, _, _) -> T.Condition condition);
      join = (fun _ -> T.Stop);
    }
    fragment

(* Make typed blocks directly from checked lowering fragments. A continuation
   can be emitted in more than one arm; each emission receives new identities
   for definitions it copies. *)
let constructFunction (A.VarGen next) ctx (func : G.definition) =
  let entry = Label 0 in
  let state =
    {
      seen =
        Set.of_list
          (List.map
             (fun (param : A.typedParam) -> param.A.id)
             func.G.typedParams);
      next = A.VarGen (max 4000 next);
      freshTypes = M.empty;
    }
  in
  let mapping, reversed, state = parameters func.G.typedParams state in
  let typedParams = List.rev reversed in
  let types =
    List.fold_left
      (fun types (param : A.typedParam) -> M.add param.A.id param.A.typ types)
      M.empty func.G.typedParams
  in
  let rec emit joins mapping ctx label params operations state builder fragment
      =
    G.emit
      {
        G.let_ =
          (fun (id, operation, rest) ->
            let typ = T.inferFromUse ctx id operation (nextUse rest) in
            let operation' = I.renameCExpr mapping operation in
            let defined, state = define id typ state in
            let types = M.add id typ ctx.F.tempTypes in
            let freshTypes = M.add defined typ state.freshTypes in
            let types, freshTypes =
              match operation with
              | A.TypedAtom (A.Var source, aliasType) ->
                  let fresh = renamedId mapping source in
                  let freshTypes =
                    match M.find_opt fresh freshTypes with
                    | Some (AST.TVar _ | AST.TInferenceVar _) ->
                        M.add fresh aliasType freshTypes
                    | _ -> freshTypes
                  in
                  (M.add source aliasType types, freshTypes)
              | _ -> (types, freshTypes)
            in
            let ctx = F.withTempTypes ctx types in
            let ctx =
              match operation with
              | A.ClosureAlloc (func, _) -> F.addClosureFunc ctx id func
              | _ -> ctx
            in
            emit joins (M.add id defined mapping) ctx label params
              ((defined, operation') :: operations)
              { state with freshTypes } builder rest);
        return =
          (fun atom ->
            let* builder =
              finish label params operations
                (Return (I.renameAtom mapping atom))
                builder
            in
            Ok (state, builder));
        jump =
          (fun (target, atom) ->
            match M.find_opt target joins with
            | None ->
                Error
                  ("SSA lowering: jump target " ^ tempText target
                 ^ " is outside lexical scope")
            | Some target ->
                let* builder =
                  finish label params operations
                    (Jump (target, [ I.renameAtom mapping atom ]))
                    builder
                in
                Ok (state, builder));
        branch =
          (fun (condition, yes, no) ->
            let yesLabel, builder = freshLabel builder in
            let noLabel, builder = freshLabel builder in
            let* builder =
              finish label params operations
                (Branch (I.renameAtom mapping condition, yesLabel, noLabel))
                builder
            in
            let* state, builder =
              emit joins mapping ctx yesLabel [] [] state builder yes
            in
            emit joins mapping ctx noLabel [] [] state builder no);
        join =
          (fun (param, continuation, incoming) ->
            let target, builder = freshLabel builder in
            let defined, state = define param.A.id param.A.typ state in
            let state =
              {
                state with
                freshTypes = M.add defined param.A.typ state.freshTypes;
              }
            in
            let* state, builder =
              emit
                (M.add param.A.id target joins)
                mapping ctx label params operations state builder incoming
            in
            let ctx =
              F.withTempTypes ctx (M.add param.A.id param.A.typ ctx.F.tempTypes)
            in
            emit joins
              (M.add param.A.id defined mapping)
              ctx target
              [ { param with A.id = defined } ]
              [] state builder continuation);
      }
      fragment
  in
  let* state, builder =
    emit M.empty mapping
      (F.withTempTypes ctx types)
      entry [] [] state
      { nextLabel = 1; builtBlocks = LabelMap.empty }
      func.G.body
  in
  Ok
    {
      id = func.G.id;
      name = func.G.name;
      typedParams;
      returnType = func.G.returnType;
      returnOwnership = func.G.returnOwnership;
      entry;
      blocks = builder.builtBlocks;
      freshValueTypes = state.freshTypes;
      entryRetained = [];
    }
