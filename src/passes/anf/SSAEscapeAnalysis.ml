(* SSAEscapeAnalysis.ml - Scalar replacement and unique fixed-block reuse on SSA ANF. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = RcTypeFacts.TempMap
module Set = ANFEffects.TempSet
module E = EscapeAnalysisFacts

type aggregate = { fields : A.atom list }

let atomUses id atom = ANFEffects.atomsUseTemp id [ atom ]
let operationUses = ANFEffects.cexprUsesTemp

let allOperations (func : S.functionDef) =
  S.LabelMap.bindings func.S.blocks
  |> List.concat_map (fun (_, block) -> block.S.operations)

let scalarAtom types = function
  | A.UnitLiteral | A.IntLiteral _ | A.BoolLiteral _ | A.FloatLiteral _ -> true
  | A.Var id ->
      Option.fold ~none:false ~some:E.isScalarType (M.find_opt id types)
  | A.StringLiteral _ | A.FuncRef _ -> false

(* An unescaped aggregate's managed payload may be read from its source:
   dropping the box only moves that value's release, which nothing can
   observe. *)
let replaceableAtom typeReg sumReg types atom =
  scalarAtom types atom
  ||
  match atom with
  | A.Var id ->
      Option.fold ~none:false
        ~some:(E.hasNonObservableDestruction typeReg sumReg true)
        (M.find_opt id types)
  | _ -> false

let scalarAggregate typeReg sumReg types = function
  | A.TupleAlloc fields
    when List.for_all (replaceableAtom typeReg sumReg types) fields ->
      Some { fields }
  | A.RecordAlloc (({ A.valueType = AST.TSum _; _ } as descriptor), fields)
    when List.length descriptor.A.fields = List.length fields
         && List.for_all (replaceableAtom typeReg sumReg types) fields ->
      Some { fields }
  | (A.RecordAlloc (descriptor, fields) | A.RecordClone (descriptor, _, fields))
    when List.length descriptor.A.fields = List.length fields
         && List.for_all
              (fun (_, typ) ->
                E.isScalarType typ
                || E.hasNonObservableDestruction typeReg sumReg true typ)
              descriptor.A.fields
         && List.for_all (replaceableAtom typeReg sumReg types) fields ->
      Some { fields }
  | _ -> None

(* Which temps each temp is copied to, which operations read it, and which
   temps the terminators read, built once per function: an aggregate's checks
   then visit its own uses instead of every operation. *)
type uses = {
  copies : A.tempId list M.t;
  users : (A.tempId * A.cExpr) list M.t;
  inTerminators : Set.t;
}

let push key value map =
  M.update key (fun known -> Some (value :: Option.value ~default:[] known)) map

let indexUses ?(includeReturns = true) (func : S.functionDef) operations =
  List.fold_left
    (fun index ((id, operation) as entry) ->
      let copies =
        match operation with
        | A.Atom (A.Var origin) | A.TypedAtom (A.Var origin, _) ->
            push origin id index.copies
        | _ -> index.copies
      in
      let users =
        Set.fold
          (fun used users -> push used entry users)
          (ANFEffects.cexprTempUses operation)
          index.users
      in
      { index with copies; users })
    {
      copies = M.empty;
      users = M.empty;
      inTerminators =
        S.LabelMap.fold
          (fun _ block temps ->
            match block.S.terminator with
            | S.Return _ when not includeReturns -> temps
            | S.Return atom | S.Branch (atom, _, _) ->
                ANFEffects.addAtomUse atom temps
            | S.Jump (_, args) ->
                List.fold_right ANFEffects.addAtomUse args temps)
          func.S.blocks Set.empty;
    }
    operations

let aliasesOf index source =
  let rec collect known = function
    | [] -> known
    | id :: rest when Set.mem id known -> collect known rest
    | id :: rest ->
        collect (Set.add id known)
          (Option.value ~default:[] (M.find_opt id index.copies) @ rest)
  in
  collect Set.empty [ source ]

let aggregateHasOnlyLocalUses index source =
  let tracked = aliasesOf index source in
  let valid (id, operation) =
    if
      id = source
      || not (Set.exists (fun id -> operationUses id operation) tracked)
    then true
    else
      match operation with
      | (A.Atom (A.Var origin) | A.TypedAtom (A.Var origin, _))
        when Set.mem origin tracked ->
          true
      | (A.TupleGet (A.Var origin, _) | A.RecordGet (_, A.Var origin, _))
        when Set.mem origin tracked ->
          true
      | A.RecordClone (_, A.Var origin, fields) when Set.mem origin tracked ->
          not (Set.exists (fun id -> ANFEffects.atomsUseTemp id fields) tracked)
      | _ -> false
  in
  Set.for_all
    (fun id ->
      List.for_all valid (Option.value ~default:[] (M.find_opt id index.users)))
    tracked
  && not (Set.exists (fun id -> Set.mem id index.inTerminators) tracked)

let hasOnlyLocalAggregateUses func result =
  aggregateHasOnlyLocalUses (indexUses func (allOperations func)) result

let tryField index aggregate =
  match if index < 0 then None else List.nth_opt aggregate.fields index with
  | Some field -> field
  | None ->
      Crash.crash
        ("SSA escape analysis: projection index " ^ string_of_int index
       ^ " is out of bounds")

let rec replaceScalars typeReg sumReg remaining (func : S.functionDef) =
  let operations = allOperations func in
  let index = indexUses func operations in
  let aggregates =
    List.filter_map
      (fun (id, operation) ->
        Option.bind
          (scalarAggregate typeReg sumReg func.S.freshValueTypes operation)
          (fun aggregate ->
            if aggregateHasOnlyLocalUses index id then Some (id, aggregate)
            else None))
      operations
    |> M.of_list
  in
  if M.is_empty aggregates then func
  else
    let aliases =
      M.fold
        (fun source aggregate known ->
          Set.fold
            (fun id current -> M.add id aggregate current)
            (aliasesOf index source) known)
        aggregates M.empty
    in
    let rewrite (id, operation) =
      if M.mem id aliases then None
      else
        let replacement =
          match operation with
          | A.TupleGet (A.Var source, index)
          | A.RecordGet (_, A.Var source, index) ->
              Option.map
                (fun aggregate -> A.Atom (tryField index aggregate))
                (M.find_opt source aliases)
          | A.RecordClone (descriptor, A.Var source, fields)
            when M.mem source aliases ->
              Some (A.RecordAlloc (descriptor, fields))
          | _ -> None
        in
        Some (id, Option.value ~default:operation replacement)
    in
    let replaced =
      {
        func with
        S.blocks =
          S.LabelMap.map
            (fun block ->
              {
                block with
                S.operations = List.filter_map rewrite block.S.operations;
              })
            func.S.blocks;
      }
    in
    (* Removing a record can expose its nested tuple as projection-only.
     Bound rescans for pathological chains of nested constructors. *)
    if remaining = 0 then replaced
    else replaceScalars typeReg sumReg (remaining - 1) replaced

type loopLayout =
  | Tuple of AST.semanticType list
  | Record of A.recordDescriptor

let fieldTypes = function
  | Tuple types -> types
  | Record descriptor -> List.map snd descriptor.A.fields

let loopLayout typeReg = function
  | AST.TTuple (_ :: _ :: _ as types) -> Some (Tuple types)
  | AST.TRecord (name, args) -> (
      match StringOrder.Map.find_opt name typeReg with
      | Some info
        when List.length info.TypeRegistries.typeParams = List.length args ->
          Some (Record (TypeSubstitution.recordDescriptor name args info))
      | _ -> None)
  | _ -> None

let constructorFields layout operation =
  match (layout, operation) with
  | Tuple types, A.TupleAlloc values when List.length types = List.length values
    ->
      Some values
  | ( Record descriptor,
      (A.RecordAlloc (target, values) | A.RecordClone (target, _, values)) )
    when descriptor = target && List.length target.A.fields = List.length values
    ->
      Some values
  | _ -> None

type loopBackedge = ForwardFields | ConstructFields of A.atom list

type aggregateLoop = {
  position : int;
  aliases : Set.t;
  layout : loopLayout;
  backedges : loopBackedge M.t;
}

(* Both native targets have eight argument registers per bank. Overflow
   would either repack the state on each call or fail for Float arguments. *)
let fitsWorker params types =
  let count (words, floats) = function
    | AST.TFloat64 -> (words, floats + 1)
    | _ -> (words + 1, floats)
  in
  (* The aggregate itself occupies one word in the original signature. *)
  let other =
    List.fold_left
      (fun counts (p : A.typedParam) -> count counts p.A.typ)
      (-1, 0) params
  in
  let words, floats = List.fold_left count other types in
  words <= 8 && floats <= 8

(* Split one accumulator before ownership inference. The worker borrows
   or consumes each field under the ordinary call rules. Removing the
   container must not move any observable child destruction. *)
let aggregateLoop typeReg sumReg (func : S.functionDef) =
  let candidates =
    List.mapi
      (fun position (param : A.typedParam) ->
        match param.A.typ with
        | AST.TTuple _ | AST.TRecord _ -> Some (position, param)
        | _ -> None)
      func.S.typedParams
    |> List.filter_map Fun.id
  in
  if
    candidates = [] || func.S.entryRetained <> []
    || func.S.returnOwnership <> A.OwnedReturn
  then None
  else
    let tailCalls =
      S.LabelMap.fold
        (fun _ (block : S.block) calls ->
          match (block.S.terminator, List.rev block.S.operations) with
          | S.Return (A.Var returned), (id, A.Call (callee, args)) :: _
            when id = returned && callee = func.S.id ->
              M.add id args calls
          | _ -> calls)
        func.S.blocks M.empty
    in
    if M.is_empty tailCalls then None
    else
      let operations = allOperations func in
      (* A direct return can rebuild the final value. Passing it to a
         continuation would require splitting the block parameter too. *)
      let uses = indexUses ~includeReturns:false func operations in
      let definitions =
        List.fold_left
          (fun defs (id, operation) ->
            match operation with
            | A.TupleAlloc _ | A.RecordAlloc _ | A.RecordClone _ ->
                Set.fold
                  (fun alias known -> M.add alias operation known)
                  (aliasesOf uses id) defs
            | _ -> defs)
          M.empty operations
      in
      let eligible typ =
        E.isScalarType typ
        ||
        match typ with
        | AST.TList _ | AST.TString ->
            E.hasNonObservableDestruction typeReg sumReg true typ
        | _ -> false
      in
      let ( let* ) = Option.bind in
      List.find_map
        (fun (position, (param : A.typedParam)) ->
          let* layout = loopLayout typeReg param.A.typ in
          let types = fieldTypes layout in
          if
            types = []
            || not
                 (fitsWorker func.S.typedParams types
                 && List.for_all eligible types)
          then None
          else
            let aliases = aliasesOf uses param.A.id in
            let backedges =
              M.filter_map
                (fun _ args ->
                  match List.nth_opt args position with
                  | Some (A.Var arg) when Set.mem arg aliases ->
                      Some ForwardFields
                  | Some (A.Var arg) ->
                      let* operation = M.find_opt arg definitions in
                      let* fields = constructorFields layout operation in
                      Some (ConstructFields fields)
                  | _ -> None)
                tailCalls
            in
            let valid (id, operation) =
              match operation with
              | A.TupleGet (A.Var source, _) when Set.mem source aliases -> (
                  match layout with Tuple _ -> true | Record _ -> false)
              | A.RecordGet (descriptor, A.Var source, _)
                when Set.mem source aliases ->
                  layout = Record descriptor
              | A.RecordClone (descriptor, A.Var source, fields)
                when Set.mem source aliases ->
                  (* The update already contains every field, including
                   explicit projections for the unchanged ones. *)
                  layout = Record descriptor
                  && not
                       (Set.exists
                          (fun alias -> ANFEffects.atomsUseTemp alias fields)
                          aliases)
              | A.Atom (A.Var source) when Set.mem source aliases -> true
              | A.TypedAtom (A.Var source, typ) when Set.mem source aliases ->
                  typ = param.A.typ
              | A.Call (_, args) when M.mem id backedges ->
                  List.mapi
                    (fun index arg ->
                      index = position
                      || not
                           (Set.exists
                              (fun alias -> atomUses alias arg)
                              aliases))
                    args
                  |> List.for_all Fun.id
              | _ -> false
            in
            if
              M.cardinal backedges = M.cardinal tailCalls
              && M.exists
                   (fun _ fields ->
                     match fields with
                     | ConstructFields _ -> true
                     | ForwardFields -> false)
                   backedges
              && Set.for_all
                   (fun alias ->
                     (not (Set.mem alias uses.inTerminators))
                     && List.for_all valid
                          (Option.value ~default:[]
                             (M.find_opt alias uses.users)))
                   aliases
            then Some { position; aliases; layout; backedges }
            else None)
        candidates

let spliceAt position replacement values =
  List.concat
    (List.mapi
       (fun index value -> if index = position then replacement else [ value ])
       values)

let splitAggregateLoop (func : S.functionDef) plan workerId workerName =
  let fields, vars =
    List.fold_left
      (fun (fields, vars) typ ->
        let id, vars = A.freshVar vars in
        (({ A.id; typ } : A.typedParam) :: fields, vars))
      ([], S.freshValueGenerator func)
      (fieldTypes plan.layout)
  in
  let fields = List.rev fields in
  let fieldAtoms =
    List.map (fun (param : A.typedParam) -> A.Var param.A.id) fields
  in
  let addParams params known =
    List.fold_left
      (fun known (param : A.typedParam) -> M.add param.A.id param.A.typ known)
      known params
  in
  let result, _ = A.freshVar vars in
  let params =
    List.map (fun (param : A.typedParam) -> A.Var param.A.id) func.S.typedParams
  in
  let input =
    match List.nth_opt params plan.position with
    | Some value -> value
    | None -> Crash.crash "Scalar loop parameter position is out of range"
  in
  let entry : S.block =
    {
      S.label = func.S.entry;
      parameters = [];
      operations =
        List.mapi
          (fun index (param : A.typedParam) ->
            let projection =
              match plan.layout with
              | Tuple _ -> A.TupleGet (input, index)
              | Record descriptor -> A.RecordGet (descriptor, input, index)
            in
            (param.A.id, projection))
          fields
        @ [
            (result, A.Call (workerId, spliceAt plan.position fieldAtoms params));
          ];
      terminator = S.Return (A.Var result);
    }
  in
  let wrapper =
    {
      func with
      S.blocks = S.LabelMap.singleton entry.S.label entry;
      freshValueTypes =
        addParams
          (func.S.typedParams @ fields)
          (M.singleton result func.S.returnType);
    }
  in
  let rewrite (id, operation) =
    if Set.mem id plan.aliases then None
    else
      let operation =
        match (operation, M.find_opt id plan.backedges) with
        | A.Call (_, args), Some fields ->
            let fields =
              match fields with
              | ForwardFields -> fieldAtoms
              | ConstructFields fields -> fields
            in
            A.Call (workerId, spliceAt plan.position fields args)
        | A.RecordClone (descriptor, A.Var source, values), _
          when Set.mem source plan.aliases ->
            A.RecordAlloc (descriptor, values)
        | ( ( A.TupleGet (A.Var source, index)
            | A.RecordGet (_, A.Var source, index) ),
            _ )
          when Set.mem source plan.aliases -> (
            match List.nth_opt fieldAtoms index with
            | Some field -> A.Atom field
            | None -> Crash.crash "Loop field projection is out of range")
        | _ -> operation
      in
      Some (id, operation)
  in
  let types =
    addParams fields
      (M.filter
         (fun id _ -> not (Set.mem id plan.aliases))
         func.S.freshValueTypes)
  in
  let rebuild label block (blocks, types, vars) =
    let operations = List.filter_map rewrite block.S.operations in
    let block, types, vars =
      match block.S.terminator with
      | S.Return (A.Var source) when Set.mem source plan.aliases ->
          (* Each exit defines a distinct result. RC insertion acquires the
             child edges before it releases the final loop inputs. *)
          let id, vars = A.freshVar vars in
          let make =
            match plan.layout with
            | Tuple _ -> A.TupleAlloc fieldAtoms
            | Record descriptor -> A.RecordAlloc (descriptor, fieldAtoms)
          in
          ( {
              block with
              S.operations = operations @ [ (id, make) ];
              terminator = S.Return (A.Var id);
            },
            M.add id func.S.returnType types,
            vars )
      | _ -> ({ block with S.operations }, types, vars)
    in
    (S.LabelMap.add label block blocks, types, vars)
  in
  let blocks, freshValueTypes, _ =
    S.LabelMap.fold rebuild func.S.blocks (S.LabelMap.empty, types, vars)
  in
  let worker =
    {
      func with
      S.id = workerId;
      name = workerName;
      typedParams = spliceAt plan.position fields func.S.typedParams;
      freshValueTypes;
      blocks;
    }
  in
  [ wrapper; worker ]

(* A locally constructed argument already exposes the worker inputs.
   Bypass the borrowing wrapper so that a dying list can reach a consuming
   parameter directly. Scalar replacement decides whether the original
   container must survive for other uses. *)
let exposeLoopInputs plans (func : S.functionDef) =
  let rewrite block =
    let step constructors ((id, operation) as binding) =
      match operation with
      | A.TupleAlloc _ | A.RecordAlloc _ | A.RecordClone _ ->
          (M.add id operation constructors, binding)
      | A.Call (target, args) ->
          let ( let* ) = Option.bind in
          let expose () =
            let* plan, name = FunctionIdMap.tryFind target plans in
            let* arg = List.nth_opt args plan.position in
            match arg with
            | A.Var source ->
                let* constructor = M.find_opt source constructors in
                let* fields = constructorFields plan.layout constructor in
                let args = spliceAt plan.position fields args in
                Some (id, A.Call (AST.generatedFunctionId name, args))
            | _ -> None
          in
          (constructors, Option.value ~default:binding (expose ()))
      | _ -> (constructors, binding)
    in
    let _, operations = List.fold_left_map step M.empty block.S.operations in
    { block with S.operations }
  in
  { func with S.blocks = S.LabelMap.map rewrite func.S.blocks }

let splitAggregateLoops typeReg sumReg reservedIds functions =
  (* The registry already indexes every library name. Probe it only when
     a worker is needed instead of copying it for every entry expression. *)
  let usedNames =
    List.fold_left
      (fun names (func : S.functionDef) ->
        StringOrder.Set.add func.S.name names)
      StringOrder.Set.empty functions
  in
  let rec freshName used name =
    if StringOrder.Map.mem name reservedIds || StringOrder.Set.mem name used
    then freshName used (name ^ "_")
    else name
  in
  let plans, _ =
    List.fold_left
      (fun (plans, used) (func : S.functionDef) ->
        match aggregateLoop typeReg sumReg func with
        | None -> (plans, used)
        | Some plan ->
            let name = freshName used (func.S.name ^ "__scalar_loop") in
            ( FunctionIdMap.add func.S.id (plan, name) plans,
              StringOrder.Set.add name used ))
      (FunctionIdMap.empty, usedNames)
      functions
  in
  if FunctionIdMap.isEmpty plans then functions
  else
    List.concat_map
      (fun (func : S.functionDef) ->
        match FunctionIdMap.tryFind func.S.id plans with
        | None -> [ func ]
        | Some (plan, name) ->
            splitAggregateLoop func plan (AST.generatedFunctionId name) name)
      functions
    |> List.map (exposeLoopInputs plans)

type aggregateJoin = {
  parameter : int;
  joinFields : A.typedParam list;
  incomingFields : A.atom list S.LabelMap.t;
}

(* Keep common fields as ordinary block arguments when every incoming value
   is a known fixed aggregate and the merged value is only read by projection. *)
let scalarizeAggregateJoins (func : S.functionDef) =
  let candidates =
    S.LabelMap.filter_map
      (fun _ (block : S.block) ->
        let parameters =
          List.mapi
            (fun index (param : A.typedParam) ->
              match param.A.typ with
              | AST.TTuple types when List.for_all E.isScalarType types ->
                  Some (index, param)
              | AST.TRecord _ -> Some (index, param)
              | _ -> None)
            block.S.parameters
          |> List.filter_map Fun.id
        in
        if parameters = [] then None else Some parameters)
      func.S.blocks
  in
  let incoming =
    if S.LabelMap.is_empty candidates then S.LabelMap.empty
    else
      S.LabelMap.fold
        (fun label (block : S.block) incoming ->
          match block.S.terminator with
          | S.Jump (target, args) when S.LabelMap.mem target candidates ->
              S.LabelMap.update target
                (fun previous ->
                  Some ((label, args) :: Option.value ~default:[] previous))
                incoming
          | _ -> incoming)
        func.S.blocks S.LabelMap.empty
  in
  if
    not
      (S.LabelMap.exists
         (fun _ edges -> match edges with _ :: _ :: _ -> true | _ -> false)
         incoming)
  then func
  else
    let operations = allOperations func in
    let uses = indexUses func operations in
    let constructors =
      List.fold_left
        (fun known (id, operation) ->
          let candidate =
            match (operation, M.find_opt id func.S.freshValueTypes) with
            | A.TupleAlloc values, Some (AST.TTuple fieldTypes) ->
                Some (fieldTypes, values)
            | ( A.RecordAlloc
                  ({ A.valueType = AST.TRecord _; fields; _ }, values),
                _ ) ->
                Some (List.map snd fields, values)
            | _ -> None
          in
          match candidate with
          | Some (fieldTypes, values)
            when List.for_all E.isScalarType fieldTypes ->
              Set.fold
                (fun alias known -> M.add alias (fieldTypes, values) known)
                (aliasesOf uses id) known
          | _ -> known)
        M.empty operations
    in
    let plan candidates predecessorArgs =
      List.find_map
        (fun (parameter, (param : A.typedParam)) ->
          let projections = aliasesOf uses param.A.id in
          let eligible =
            Set.for_all
              (fun alias ->
                (not (Set.mem alias uses.inTerminators))
                && List.for_all
                     (function
                       | ( _,
                           ( A.Atom (A.Var source)
                           | A.TypedAtom (A.Var source, _)
                           | A.TupleGet (A.Var source, _)
                           | A.RecordGet (_, A.Var source, _) ) ) ->
                           Set.mem source projections
                       | _ -> false)
                     (Option.value ~default:[] (M.find_opt alias uses.users)))
              projections
          in
          if not eligible then None
          else
            let fields =
              List.filter_map
                (fun (label, args) ->
                  match List.nth_opt args parameter with
                  | Some (A.Var value) ->
                      Option.map
                        (fun (types, values) -> (label, types, values))
                        (M.find_opt value constructors)
                  | _ -> None)
                predecessorArgs
            in
            match fields with
            | (_, fieldTypes, _) :: _
              when List.length fields = List.length predecessorArgs
                   && List.for_all
                        (fun (_, types, _) -> types = fieldTypes)
                        fields ->
                let incomingFields =
                  List.fold_left
                    (fun map (label, _, fields) ->
                      S.LabelMap.add label fields map)
                    S.LabelMap.empty fields
                in
                Some (parameter, fieldTypes, incomingFields, projections)
            | _ -> None)
        candidates
    in
    let plans, _, types, rewritten =
      S.LabelMap.fold
        (fun label parameters ((plans, vars, types, rewritten) as state) ->
          match S.LabelMap.find_opt label incoming with
          | Some (_ :: _ :: _ as incoming) -> (
              match plan parameters incoming with
              | None -> state
              | Some (parameter, fieldTypes, incomingFields, projections) ->
                  let fields, vars, types =
                    List.fold_left
                      (fun (fields, vars, types) typ ->
                        let id, vars = A.freshVar vars in
                        ( ({ A.id; typ } : A.typedParam) :: fields,
                          vars,
                          M.add id typ types ))
                      ([], vars, types) fieldTypes
                  in
                  let joinFields = List.rev fields in
                  let plan = { parameter; joinFields; incomingFields } in
                  let rewritten =
                    Set.fold
                      (fun id known -> M.add id joinFields known)
                      projections rewritten
                  in
                  (S.LabelMap.add label plan plans, vars, types, rewritten))
          | _ -> state)
        candidates
        ( S.LabelMap.empty,
          S.freshValueGenerator func,
          func.S.freshValueTypes,
          M.empty )
    in
    if S.LabelMap.is_empty plans then func
    else
      let rewrite (id, operation) =
        if M.mem id rewritten then None
        else
          match operation with
          | A.TupleGet (A.Var source, index)
          | A.RecordGet (_, A.Var source, index) -> (
              match M.find_opt source rewritten with
              | None -> Some (id, operation)
              | Some fields -> (
                  match List.nth_opt fields index with
                  | Some (field : A.typedParam) ->
                      Some (id, A.Atom (A.Var field.A.id))
                  | None ->
                      Crash.crash "Scalar join field index is out of range"))
          | _ -> Some (id, operation)
      in
      let blocks =
        S.LabelMap.mapi
          (fun label (block : S.block) ->
            let parameters =
              match S.LabelMap.find_opt label plans with
              | Some plan ->
                  spliceAt plan.parameter plan.joinFields block.S.parameters
              | None -> block.S.parameters
            in
            let terminator =
              match block.S.terminator with
              | S.Jump (target, args) -> (
                  match S.LabelMap.find_opt target plans with
                  | Some plan -> (
                      match S.LabelMap.find_opt label plan.incomingFields with
                      | Some fields ->
                          S.Jump (target, spliceAt plan.parameter fields args)
                      | None ->
                          Crash.crash "Scalar join is missing an incoming edge")
                  | None -> block.S.terminator)
              | _ -> block.S.terminator
            in
            {
              block with
              S.parameters;
              terminator;
              operations = List.filter_map rewrite block.S.operations;
            })
          func.S.blocks
      in
      {
        func with
        S.blocks;
        freshValueTypes = M.filter (fun id _ -> not (M.mem id rewritten)) types;
      }

let usesAny ids operation =
  Set.exists (fun id -> operationUses id operation) ids

module B = S.LabelMap
module Live = RcSSAValueLiveness

(* A jump may transfer an owned value even when its parameter is unused.
   Count every argument as a use until RC insertion has chosen the owners. *)
let reuseLiveness (func : S.functionDef) =
  let parameters =
    B.fold
      (fun _ block parameters ->
        List.fold_left
          (fun ids (param : A.typedParam) -> Set.add param.A.id ids)
          parameters block.S.parameters)
      func.S.blocks Set.empty
  in
  Live.analyze ~owned:parameters func

(* Retain the tags even for a single layout. Another predecessor can
   contribute a different payload to the same block parameter. *)
module Tags = Map.Make (Int64)

type sourceLayout =
  | Known of A.recordDescriptor
  | Variants of AST.semanticType * A.recordDescriptor Tags.t

let layoutType = function
  | Known desc -> desc.A.valueType
  | Variants (typ, _) -> typ

let tagged = function Variants _ -> true | Known _ -> false

let variants typ choices =
  if Tags.is_empty choices then None else Some (Variants (typ, choices))

let allocationLayout desc values =
  match (desc.A.valueType, values) with
  | (AST.TSum _ as typ), A.IntLiteral (A.Int64 tag) :: _ ->
      Variants (typ, Tags.singleton tag desc)
  | _ -> Known desc

let joinLayouts left right =
  match (left, right) with
  | Variants (typ, a), Variants (other, b) when typ = other ->
      (* A tag uniquely determines the payload for an instantiated sum. *)
      Some (Variants (typ, Tags.union (fun _ x _ -> Some x) a b))
  | Known a, Known b when a = b -> Some left
  | _ -> None

type reusePlan = {
  source : A.atom;
  target : A.recordDescriptor;
  values : A.atom list;
  fallthrough : A.recordDescriptor;
  oldTag : A.tempId option;
  tests : (int64 * A.recordDescriptor) list;
}

(* Keep one static cleanup for a common layout. Otherwise let the most
   frequent layout fall through. Bound code growth even for local reuse,
   where the consuming worker budget does not apply. *)
let cleanup layout =
  match layout with
  | Known desc -> Some (desc, [])
  | Variants (_, choices) -> (
      match Tags.bindings choices with
      | [] -> Crash.crash "Empty set of possible sum tags"
      | (_, desc) :: rest as cases ->
          if List.for_all (fun (_, d) -> d = desc) rest then Some (desc, [])
          else
            (* With at most three tests, one of the first four tags
               must use the fallthrough layout. A large sum with one
               exceptional payload can therefore still reuse its box. *)
            let maxTests = 3 in
            let choose ((_, tests) as best) (_, desc) =
              let others = List.filter (fun (_, d) -> d <> desc) cases in
              if List.length others < List.length tests then (desc, others)
              else best
            in
            let ((_, tests) as plan) =
              List.fold_left choose (desc, cases)
                (List.take (maxTests + 1) cases)
            in
            if List.length tests <= maxTests then Some plan else None)

type reuseProof = {
  owner : A.tempId;
  layout : sourceLayout;
  aliases : Set.t;
  projections : Set.t;
  tag : A.tempId option;
}

let reuseTarget typeReg sumReg (proof : reuseProof) operation =
  let containsSource fields =
    Set.exists (fun id -> ANFEffects.atomsUseTemp id fields) proof.aliases
  in
  let plan source target values =
    Option.bind (cleanup proof.layout) (fun (fallthrough, tests) ->
        let fits desc =
          List.length target.A.fields = List.length desc.A.fields
        in
        if fits fallthrough && List.for_all (fun (_, desc) -> fits desc) tests
        then
          Some
            { source; target; values; fallthrough; oldTag = proof.tag; tests }
        else None)
  in
  match (proof.layout, operation) with
  | _, A.RecordAlloc (({ A.valueType = AST.TSum _; _ } as target), fields)
    when target.A.valueType = layoutType proof.layout
         && (not (containsSource fields))
         && E.descriptorHasNonObservableDestruction typeReg sumReg target ->
      plan (A.Var proof.owner) target fields
  | Known source, A.RecordAlloc (target, fields)
    when target = source && not (containsSource fields) ->
      plan (A.Var proof.owner) target fields
  | Known source, A.RecordClone (target, A.Var origin, fields)
    when target = source
         && Set.mem origin proof.aliases
         && not (containsSource fields) ->
      plan (A.Var origin) target fields
  | _ -> None

(* Follow borrows through projections as well as direct copies. A nested
   list element may still depend on the displaced payload after the write. *)
let mayBorrow = function
  | A.Call _ | A.IfValue _ | A.RawTake _ | A.Prim ((A.BitAnd | A.BitOr), _, _)
    ->
      true
  | operation -> RcValueFacts.isBorrowingExpr operation

let parameterLayout typeReg sumReg typ =
  match typ with
  | AST.TSum (name, args) -> (
      match StringOrder.Map.find_opt name sumReg with
      | Some info
        when List.length info.MemoryModel.typeParams = List.length args ->
          let descriptor (tag, payload) =
            match
              TypeSubstitution.boxedSumDescriptor name
                info.MemoryModel.typeParams args (Option.to_list payload)
            with
            | Ok desc -> (Int64.of_int tag, desc)
            | Error msg -> Crash.crash msg
          in
          variants typ
            (Tags.of_list (List.map descriptor info.MemoryModel.payloads))
      | _ -> None)
  | _ -> (
      match loopLayout typeReg typ with
      | Some (Record desc) -> Some (Known desc)
      | _ -> None)

(* The tag has to come from this same owner. A nested payload's tag or
   an arbitrary integer comparison says nothing about the old box. *)
let branchLayouts (proof : reuseProof) definitions condition =
  let unchanged = (Some proof, Some proof) in
  match (proof.layout, condition) with
  | Variants (typ, choices), A.Var test -> (
      let def id = M.find_opt id (Lazy.force definitions) in
      match def test with
      | Some
          (A.Prim
             ( ((A.Eq | A.Neq) as comparison),
               A.Var tag,
               A.IntLiteral (A.Int64 n) )) -> (
          match def tag with
          | Some (A.TupleGet (A.Var source, 0))
            when Set.mem source proof.aliases ->
              let yes, no = Tags.partition (fun t _ -> t = n) choices in
              let refine choices =
                Option.map
                  (fun layout -> { proof with layout; tag = Some tag })
                  (variants typ choices)
              in
              if comparison = A.Eq then (refine yes, refine no)
              else (refine no, refine yes)
          | _ -> unchanged)
      | _ -> unchanged)
  | _ -> unchanged

(* A jump either moves the unique block into one parameter or leaves it
   available under its dominating name. Passing a second copy, or keeping
   the old name live alongside the parameter, makes the block shared.
   Rename borrowed children too, since the *next* join may still use one. *)
let jumpProof (proof : reuseProof) live parameters args =
  let surviving ids = Set.filter (fun id -> Set.mem id live) ids in
  let aliases = surviving proof.aliases in
  let rec transfer moved projections parameters args =
    match (parameters, args) with
    | [], [] -> (
        match moved with
        | Some owner ->
            Some
              { proof with owner; aliases = Set.singleton owner; projections }
        (* A match may finish reading the sum in each arm. The same owner
           still dominates a shared constructor even if only scalars cross
           the join. Keep its proof until all predecessors agree. *)
        | None
          when Set.is_empty aliases && Set.is_empty projections
               && not (tagged proof.layout) ->
            None
        | None -> Some { proof with aliases; projections })
    | (p : A.typedParam) :: ps, arg :: rest -> (
        if Set.mem p.A.id proof.aliases || Set.mem p.A.id proof.projections then
          None
        else
          match arg with
          | A.Var id when Set.mem id proof.aliases ->
              if
                Option.is_some moved
                || (not (Set.is_empty aliases))
                || p.A.typ <> layoutType proof.layout
              then None
              else transfer (Some p.A.id) projections ps rest
          | A.Var id when Set.mem id proof.projections ->
              transfer moved (Set.add p.A.id projections) ps rest
          | _ -> transfer moved projections ps rest)
    | _ -> Crash.crash "Constructor reuse: jump arity mismatch"
  in
  transfer None (surviving proof.projections) parameters args

(* Each owner can cross a join once, when distinct predecessors have
   supplied all its incoming edges. A missing proof (including an unresolved
   backedge) or a type disagreement leaves the join incomplete. A borrow
   from any arm constrains the write. *)
type incomingProof = { proof : reuseProof; seen : unit B.t; remaining : int }

let joinProof pending predecessor label count proof =
  let byOwner = Option.value ~default:M.empty (B.find_opt label pending) in
  let record proof seen remaining =
    let incoming = { proof; seen = B.add predecessor () seen; remaining } in
    let pending = B.add label (M.add proof.owner incoming byOwner) pending in
    (pending, if remaining = 0 then Some proof else None)
  in
  match M.find_opt proof.owner byOwner with
  | None -> record proof B.empty (count - 1)
  | Some prior
    when prior.remaining > 0
         && (not (B.mem predecessor prior.seen))
         && Set.equal prior.proof.aliases proof.aliases -> (
      match joinLayouts prior.proof.layout proof.layout with
      | None -> (pending, None)
      | Some layout ->
          let projections =
            Set.union prior.proof.projections proof.projections
          in
          (* Only a tag load common to every predecessor dominates the write. *)
          let tag = if proof.tag = prior.proof.tag then proof.tag else None in
          record
            { proof with layout; projections; tag }
            prior.seen (prior.remaining - 1))
  | Some _ -> (pending, None)

let reusePlans ~parameter typeReg sumReg (func : S.functionDef) sites =
  (* Common subexpression elimination can leave a single tag load in a
     dominating block for a whole chain of match arms. *)
  let definitions = lazy (M.of_seq (List.to_seq (allOperations func))) in
  let predecessors = lazy (SSAOptimization.predecessorCounts func) in
  let liveness = lazy (reuseLiveness func) in
  let blockLive facts label =
    match B.find_opt label facts with
    | Some ids -> ids
    | None -> Crash.crash "Missing liveness at a constructor edge"
  in
  let plan (initial, owner, layout, tail) state =
    let rec scan ((plans, pending) as state) (proof : reuseProof) block =
      function
      | [] -> (
          match block.S.terminator with
          | S.Branch (condition, yes, no)
            when not
                   (Set.exists (fun id -> atomUses id condition) proof.aliases)
            ->
              let live =
                blockLive (Lazy.force liveness).Live.atTerminator block.S.label
              in
              (* Inlining an overwrite can leave a consuming parameter
                 unused on this edge until the replacement constructor. *)
              if
                (not (parameter && tagged layout))
                && Set.disjoint live proof.aliases
                && Set.disjoint live proof.projections
              then state
              else
                let yesProof, noProof =
                  branchLayouts proof definitions condition
                in
                let edge next label state =
                  match next with
                  | Some next -> follow next block label [] state
                  | None -> state
                in
                state |> edge yesProof yes |> edge noProof no
          | S.Jump (label, args) -> follow proof block label args state
          | _ -> state)
      | (id, operation) :: rest -> (
          let lastUse () =
            match M.find_opt id (Lazy.force liveness).Live.afterDefinition with
            | Some live ->
                Set.disjoint proof.aliases live
                && Set.disjoint proof.projections live
            | None -> Crash.crash "Missing liveness after a constructor"
          in
          let replacement = reuseTarget typeReg sumReg proof operation in
          match replacement with
          (* A matching layout alone does not consume a live source. Keep
             looking past unrelated constructors until its last use. *)
          | Some replacement when (not (M.mem id plans)) && lastUse () ->
              (M.add id replacement plans, pending)
          | _ -> (
              match operation with
              | (A.Atom (A.Var origin) | A.TypedAtom (A.Var origin, _))
                when Set.mem origin proof.aliases ->
                  scan state
                    { proof with aliases = Set.add id proof.aliases }
                    block rest
              | (A.TupleGet (A.Var origin, _) | A.RecordGet (_, A.Var origin, _))
                when Set.mem origin proof.aliases ->
                  scan state
                    { proof with projections = Set.add id proof.projections }
                    block rest
              | _ when usesAny proof.aliases operation -> state
              | _ ->
                  let proof =
                    if
                      mayBorrow operation && usesAny proof.projections operation
                    then
                      { proof with projections = Set.add id proof.projections }
                    else proof
                  in
                  scan state proof block rest))
    and follow proof block label args ((plans, pending) as state) =
      if label = initial.S.label || label = func.S.entry then state
      else
        match
          ( B.find_opt label func.S.blocks,
            B.find_opt label (Lazy.force predecessors) )
        with
        | Some child, Some 1 when args = [] ->
            scan state proof child child.S.operations
        | Some child, Some count -> (
            let live = blockLive (Lazy.force liveness).Live.atEntry label in
            match jumpProof proof live child.S.parameters args with
            | None -> state
            | Some proof when count = 1 ->
                scan state proof child child.S.operations
            | Some proof -> (
                let pending, ready =
                  joinProof pending block.S.label label count proof
                in
                match ready with
                | None -> (plans, pending)
                | Some proof ->
                    scan (plans, pending) proof child child.S.operations))
        | _ -> Crash.crash "Missing successor of a constructor edge"
    in
    let proof =
      {
        owner;
        layout;
        aliases = Set.singleton owner;
        projections = Set.empty;
        tag = None;
      }
    in
    scan state proof initial tail
  in
  fst
    (List.fold_left
       (fun state ((_, _, source, _) as site) ->
         let safe desc =
           E.descriptorHasNonObservableDestruction typeReg sumReg desc
         in
         if
           match source with
           | Known desc -> safe desc
           | Variants (_, choices) ->
               Tags.for_all (fun _ desc -> safe desc) choices
         then plan site state
         else state)
       (M.empty, B.empty) sites)

(* Select the old layout before any write. Each arm uses ordinary
   RecordReuse, so RC retains the new children before releasing the old
   ones. Only a consuming parameter needs the trailing-count check. Keep
   each check beside its dedicated copy/reuse pair so the private worker
   pass can still remove it. All paths return to the original definition. *)
let applyReuses ~guarded plans (func : S.functionDef) =
  let nextLabel =
    B.fold (fun (S.Label n) _ next -> max next (n + 1)) func.S.blocks 0
  in
  let word n = A.IntLiteral (A.Int64 (Int64.of_int n)) in
  let fresh typ (blocks, types, vars, label) =
    let id, vars = A.freshVar vars in
    (id, (blocks, M.add id typ types, vars, label))
  in
  let label (blocks, types, vars, next) =
    (S.Label next, (blocks, types, vars, next + 1))
  in
  let emit block (blocks, types, vars, next) =
    (B.add block.S.label block blocks, types, vars, next)
  in
  let rec split block acc ops state =
    match ops with
    | [] -> emit { block with S.operations = List.rev acc } state
    | ((id, original) as binding) :: rest -> (
        match M.find_opt id plans with
        | None -> split block (binding :: acc) rest state
        | Some { source; target; values; fallthrough; oldTag; tests } ->
            let reuse desc = A.RecordReuse (desc, target, source, values) in
            if (not guarded) && tests = [] then
              split block ((id, reuse fallthrough) :: acc) rest state
            else
              let typ = target.A.valueType in
              let join, state = label state in
              let arm name parameters acc op state =
                let result, state = fresh typ state in
                emit
                  {
                    S.label = name;
                    parameters;
                    operations = List.rev ((result, op) :: acc);
                    terminator = S.Jump (join, [ A.Var result ]);
                  }
                  state
              in
              let write name parameters acc desc state =
                if not guarded then arm name parameters acc (reuse desc) state
                else
                  let yes, state = label state in
                  let no, state = label state in
                  let count, state = fresh AST.TInt64 state in
                  let unique, state = fresh AST.TBool state in
                  let offset = word (8 * List.length desc.A.fields) in
                  let test =
                    [
                      (count, A.RawGet (source, offset, Some AST.TInt64));
                      (unique, A.Prim (A.Eq, A.Var count, word 1));
                    ]
                  in
                  let guard =
                    {
                      S.label = name;
                      parameters;
                      operations = List.rev_append acc test;
                      terminator = S.Branch (A.Var unique, yes, no);
                    }
                  in
                  state |> emit guard
                  |> arm yes [] [] (reuse desc)
                  |> arm no [] [] original
              in
              let state =
                match tests with
                | [] ->
                    write block.S.label block.S.parameters acc fallthrough state
                | _ ->
                    let tag, acc, state =
                      match oldTag with
                      | Some id -> (id, acc, state)
                      | None ->
                          let id, state = fresh AST.TInt64 state in
                          (id, (id, A.TupleGet (source, 0)) :: acc, state)
                    in
                    let rec dispatch name parameters acc cases state =
                      match cases with
                      | [] -> write name parameters acc fallthrough state
                      | (n, desc) :: others ->
                          let test, state = fresh AST.TBool state in
                          let yes, state = label state in
                          let no, state = label state in
                          let check =
                            ( test,
                              A.Prim (A.Eq, A.Var tag, A.IntLiteral (A.Int64 n))
                            )
                          in
                          let branch =
                            {
                              S.label = name;
                              parameters;
                              operations = List.rev (check :: acc);
                              terminator = S.Branch (A.Var test, yes, no);
                            }
                          in
                          state |> emit branch |> write yes [] [] desc
                          |> dispatch no [] [] others
                    in
                    dispatch block.S.label block.S.parameters acc tests state
              in
              let continuation =
                {
                  S.label = join;
                  parameters = [ { A.id; typ } ];
                  operations = [];
                  terminator = block.S.terminator;
                }
              in
              (* A constructor can have a concrete tuple release type. The
                 merged result is a nominal block again, including when
                 passed directly to the next iteration. *)
              let blocks, types, vars, next = state in
              let state = (blocks, M.add id typ types, vars, next) in
              split continuation [] rest state)
  in
  let blocks, freshValueTypes, _, _ =
    B.fold
      (fun _ block -> split block [] block.S.operations)
      func.S.blocks
      (B.empty, func.S.freshValueTypes, S.freshValueGenerator func, nextLabel)
  in
  { func with S.blocks; freshValueTypes }

let reuseConstructors typeReg sumReg (func : S.functionDef) =
  (* Most functions have no pair of allocations. Skip destruction and
     liveness analysis for them. The tails share the original operation lists. *)
  let collect _ block sites =
    let rec visit sites = function
      | [] -> sites
      | (id, operation) :: tail ->
          let sites =
            match operation with
            | A.RecordAlloc (source, values)
            | A.RecordClone (source, _, values)
            | A.RecordReuse (_, source, _, values) ->
                (block, id, allocationLayout source values, tail) :: sites
            | _ -> sites
          in
          visit sites tail
    in
    visit sites block.S.operations
  in
  let plans =
    match B.fold collect func.S.blocks [] with
    | [] | [ _ ] -> M.empty
    | sites -> reusePlans ~parameter:false typeReg sumReg func (List.rev sites)
  in
  if M.is_empty plans then func else applyReuses ~guarded:false plans func

let reuseParameter typeReg sumReg (func : S.functionDef) (p : A.typedParam) =
  let constructs =
    B.exists
      (fun _ block ->
        List.exists
          (function
            | _, (A.RecordClone (target, _, _) | A.RecordAlloc (target, _)) ->
                target.A.valueType = p.A.typ
            | _ -> false)
          block.S.operations)
      func.S.blocks
  in
  if not constructs then None
  else
    Option.bind (parameterLayout typeReg sumReg p.A.typ) (fun layout ->
        let entry =
          match B.find_opt func.S.entry func.S.blocks with
          | Some block -> block
          | None -> Crash.crash "Missing entry for constructor parameter"
        in
        let plans =
          reusePlans ~parameter:true typeReg sumReg func
            [ (entry, p.A.id, layout, entry.S.operations) ]
        in
        if M.is_empty plans then None
        else Some (applyReuses ~guarded:true plans func))

let optimizeFunction typeReg sumReg func =
  let replaced =
    replaceScalars typeReg sumReg 3 (scalarizeAggregateJoins func)
  in
  reuseConstructors typeReg sumReg replaced
