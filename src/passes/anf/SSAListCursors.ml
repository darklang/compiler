(* SSAListCursors.ml - Virtualize successive list tails in bounded recursive walks. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap
module F = FunctionIdMap
module Values = ANFEffects.TempSet

let ( let* ) = Option.bind
let word n = A.IntLiteral (A.Int64 n)
let var id = A.Var id

let definitions (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block defs ->
      List.fold_left
        (fun defs (id, op) -> M.add id op defs)
        defs block.S.operations)
    func.S.blocks M.empty

let rec origin defs = function
  | A.Var id as atom -> (
      match M.find_opt id defs with
      | Some (A.Atom source | A.TypedAtom (source, _)) -> origin defs source
      | Some (A.TupleGet (tuple, index)) -> (
          match origin defs tuple with
          | A.Var tuple -> (
              match M.find_opt tuple defs with
              | Some (A.TupleAlloc fields) -> (
                  match List.nth_opt fields index with
                  | Some field -> origin defs field
                  | None -> atom)
              | _ -> atom)
          | _ -> atom)
      | _ -> atom)
  | atom -> atom

let findName names id = F.tryFind id names
let hasName names name id = findName names id = Some name

let isReverse names target =
  match findName names target with
  | Some name -> String.starts_with ~prefix:"Darklang.Stdlib.List.reverse_" name
  | None -> false

type cursor = {
  source : A.tempId;
  argument : int;
  read : AST.functionId;
  borrow : bool;
  index : A.tempId;
  remaining : A.tempId;
}

type plan = {
  walk : S.functionDef;
  reverse : (S.functionDef * S.functionDef) option;
  slow : S.functionDef;
  entry : S.functionDef;
  cursors : cursor list;
}

type builder = { next : A.varGen; types : AST.semanticType M.t }

let builder (func : S.functionDef) =
  { next = S.freshValueGenerator func; types = func.S.freshValueTypes }

let fresh typ state =
  let id, next = A.freshVar state.next in
  (id, { next; types = M.add id typ state.types })

let bind op typ state =
  let id, state = fresh typ state in
  ((id, op), state)

let resolve ids name = StringOrder.Map.find_opt name ids

let tailRoot names defs value =
  match origin defs value with
  | A.Var id -> (
      match M.find_opt id defs with
      | Some (A.Call (target, [ source ]))
        when hasName names "Darklang.Stdlib.List.__tail_i64" target ->
          Some (origin defs source)
      | _ -> None)
  | _ -> None

let termUses = function
  | S.Return value | S.Branch (value, _, _) ->
      ANFEffects.addAtomUse value Values.empty
  | S.Jump (_, args) ->
      List.fold_left
        (fun uses arg -> ANFEffects.addAtomUse arg uses)
        Values.empty args

let rewriteWorker names defs cursors state backwards id name
    (func : S.functionDef) =
  let origin = origin defs in
  let cursorOf value =
    List.find_opt (fun c -> origin value = var c.source) cursors
  in
  let virtualDefinition id =
    let value = var id in
    Option.is_some (cursorOf value)
    ||
    match tailRoot names defs value with
    | Some src -> Option.is_some (cursorOf src)
    | None -> false
  in
  let virtualValues =
    M.fold
      (fun id _ values ->
        if virtualDefinition id then Values.add id values else values)
      defs
      (Values.of_list (List.map (fun c -> c.source) cursors))
  in
  (* The tuple created by a simultaneous cons match is only a way to name
     its inputs. Any surviving use of it, a tail, or the cursor root rejects
     the worker, so visible list values still use the ordinary traversal. *)
  let forbidden =
    M.fold
      (fun id op values ->
        match op with
        | A.TupleAlloc fields
          when List.exists
                 (fun field ->
                   match field with
                   | A.Var v -> Values.mem v virtualValues
                   | _ -> false)
                 fields ->
            Values.add id values
        | _ -> values)
      defs virtualValues
  in
  let allowed uses = Values.is_empty (Values.inter uses forbidden) in
  let plainArgs args =
    List.for_all
      (fun value -> allowed (ANFEffects.addAtomUse value Values.empty))
      args
  in
  let advance (bindings, args, state) c =
    let step = if backwards then A.Sub else A.Add in
    let ((index, _) as nextIndex), state =
      bind (A.Prim (step, var c.index, word 1L)) AST.TInt64 state
    in
    let ((remaining, _) as nextRemaining), state =
      bind (A.Prim (A.Sub, var c.remaining, word 1L)) AST.TInt64 state
    in
    ( nextRemaining :: nextIndex :: bindings,
      var remaining :: var index :: args,
      state )
  in
  let rewrite block state ((result, op) as binding) =
    let keep () =
      if allowed (ANFEffects.cexprTempUses op) then Some ([ binding ], state)
      else None
    in
    match op with
    | A.Call (target, args) when target = func.S.id ->
        if block.S.terminator <> S.Return (var result) then None
        else
          let args =
            List.mapi
              (fun position arg ->
                match
                  List.find_opt (fun c -> c.argument = position) cursors
                with
                | Some c -> var c.source
                | None -> arg)
              args
          in
          let ordinary =
            List.filteri
              (fun index _ ->
                not (List.exists (fun c -> c.argument = index) cursors))
              args
          in
          if not (plainArgs ordinary) then None
          else
            let rev, offsets, state =
              List.fold_left advance ([], [], state) cursors
            in
            Some ((result, A.Call (id, args @ List.rev offsets)) :: rev, state)
    | _ when Values.mem result forbidden -> Some ([], state)
    | A.BorrowedCall (target, [ list ])
      when hasName names "Darklang.Stdlib.List.__headUnsafe_i64" target -> (
        match cursorOf list with
        | Some c when c.borrow ->
            Some
              ( [
                  ( result,
                    A.BorrowedCall (c.read, [ var c.source; var c.index ]) );
                ],
                state )
        | _ -> keep ())
    | A.Call (target, [ list ])
      when hasName names "Darklang.Stdlib.List.__headUnsafeFloat" target -> (
        match cursorOf list with
        | Some c when not c.borrow ->
            Some
              ( [ (result, A.Call (c.read, [ var c.source; var c.index ])) ],
                state )
        | _ -> keep ())
    | A.Call (target, [ list ])
      when hasName names "Darklang.Stdlib.List.__length_i64" target
           || hasName names "Darklang.Stdlib.List.__lengthFloat" target -> (
        match cursorOf list with
        | Some c -> Some ([ (result, A.Atom (var c.remaining)) ], state)
        | None -> keep ())
    | A.Prim (((A.Eq | A.Neq) as comparison), value, A.IntLiteral (A.Int64 0L))
    | A.Prim (((A.Eq | A.Neq) as comparison), A.IntLiteral (A.Int64 0L), value)
      -> (
        match cursorOf value with
        | Some c ->
            Some
              ( [ (result, A.Prim (comparison, var c.remaining, word 0L)) ],
                state )
        | None -> keep ())
    | _ -> keep ()
  in
  let* blocks, state =
    S.LabelMap.fold
      (fun label block current ->
        let* blocks, state = current in
        if not (allowed (termUses block.S.terminator)) then None
        else
          let* operations, state =
            List.fold_left
              (fun current binding ->
                let* ops, state = current in
                let* rewritten, state = rewrite block state binding in
                Some (rewritten @ ops, state))
              (Some ([], state))
              block.S.operations
          in
          Some
            ( S.LabelMap.add label
                { block with S.operations = List.rev operations }
                blocks,
              state ))
      func.S.blocks
      (Some (S.LabelMap.empty, state))
  in
  let offsets =
    List.concat_map
      (fun c ->
        [
          { A.id = c.index; typ = AST.TInt64 };
          { A.id = c.remaining; typ = AST.TInt64 };
        ])
      cursors
  in
  Some
    {
      func with
      S.id;
      name;
      typedParams = func.S.typedParams @ offsets;
      blocks;
      freshValueTypes = state.types;
    }

(* Beyond a small fixed bound, keep the original persistent traversal rather
   than paying for indexed tree descent on every element of an arbitrary list. *)
let makeEntry ids cursors backwards id name fast slow (func : S.functionDef) =
  let ( let* ) = Option.bind in
  let* length = resolve ids "Darklang.Stdlib.List.__length_i64" in
  let* reverse =
    if backwards then
      Option.map Option.some (resolve ids "Darklang.Stdlib.List.reverse_i64")
    else Some None
  in
  let entry = S.Label 0 and indexed = S.Label 1 and ordinary = S.Label 2 in
  let lengths, indices, reversed, checks, offsets, replacements, keep, state =
    List.fold_left
      (fun ( lengths,
             indices,
             reversed,
             checks,
             offsets,
             replacements,
             keep,
             state ) cursor ->
        let ((size, _) as lengthOp), state =
          bind (A.Call (length, [ var cursor.source ])) AST.TInt64 state
        in
        let ((check, _) as checkOp), state =
          bind (A.Prim (A.Lte, var size, word 1024L)) AST.TBool state
        in
        let ((accept, _) as andOp), state =
          bind (A.Prim (A.And, keep, var check)) AST.TBool state
        in
        let indices, index, state =
          if backwards then
            let ((index, _) as start), state =
              bind (A.Prim (A.Sub, var size, word 1L)) AST.TInt64 state
            in
            (start :: indices, var index, state)
          else (indices, word 0L, state)
        in
        let reversed, replacements, state =
          match reverse with
          | Some target ->
              let ((result, _) as op), state =
                bind
                  (A.Call (target, [ var cursor.source ]))
                  (AST.TList AST.TInt64) state
              in
              ( op :: reversed,
                M.add cursor.source (var result) replacements,
                state )
          | None -> (reversed, replacements, state)
        in
        ( lengthOp :: lengths,
          indices,
          reversed,
          andOp :: checkOp :: checks,
          var size :: index :: offsets,
          replacements,
          var accept,
          state ))
      ([], [], [], [], [], M.empty, A.BoolLiteral true, builder func)
      cursors
  in
  let args =
    List.map (fun (p : A.typedParam) -> var p.A.id) func.S.typedParams
  in
  let ((fastResult, _) as fastCall), state =
    bind (A.Call (fast.S.id, args @ List.rev offsets)) func.S.returnType state
  in
  let slowArgs =
    List.map
      (fun (p : A.typedParam) ->
        Option.value ~default:(var p.A.id) (M.find_opt p.A.id replacements))
      func.S.typedParams
  in
  let ((slowResult, _) as slowCall), state =
    bind (A.Call (slow.S.id, slowArgs)) func.S.returnType state
  in
  let blocks =
    [
      ( entry,
        {
          S.label = entry;
          parameters = [];
          operations = List.rev lengths @ List.rev checks;
          terminator = S.Branch (keep, indexed, ordinary);
        } );
      ( indexed,
        {
          S.label = indexed;
          parameters = [];
          operations = List.rev indices @ [ fastCall ];
          terminator = S.Return (var fastResult);
        } );
      ( ordinary,
        {
          S.label = ordinary;
          parameters = [];
          operations = List.rev reversed @ [ slowCall ];
          terminator = S.Return (var slowResult);
        } );
    ]
    |> List.to_seq |> S.LabelMap.of_seq
  in
  Some { func with S.id; name; entry; blocks; freshValueTypes = state.types }

let plan ids names (func : S.functionDef) =
  if
    String.starts_with ~prefix:"Darklang.Stdlib." func.S.name
    || S.LabelMap.cardinal func.S.blocks > 24
    || not
         (List.exists
            (fun (p : A.typedParam) ->
              match p.A.typ with AST.TList _ -> true | _ -> false)
            func.S.typedParams)
  then None
  else
    let defs = definitions func in
    let recursive =
      M.fold
        (fun _ op args ->
          match op with
          | A.Call (target, call) when target = func.S.id -> call :: args
          | _ -> args)
        defs []
    in
    let candidates, state =
      List.fold_left
        (fun (cursors, state) (argument, (p : A.typedParam)) ->
          match p.A.typ with
          | AST.TList element
            when recursive <> []
                 && List.for_all
                      (fun args ->
                        Option.bind
                          (List.nth_opt args argument)
                          (tailRoot names defs)
                        = Some (var p.A.id))
                      recursive -> (
              let borrow = element <> AST.TFloat64 in
              let read =
                if borrow then "__digitsGetAt_i64" else "__digitsGetAt_f64"
              in
              match resolve ids ("Darklang.Stdlib.List." ^ read) with
              | Some read ->
                  let index, state = fresh AST.TInt64 state in
                  let remaining, state = fresh AST.TInt64 state in
                  ( { source = p.A.id; argument; read; borrow; index; remaining }
                    :: cursors,
                    state )
              | None -> (cursors, state))
          | _ -> (cursors, state))
        ([], builder func)
        (List.mapi (fun n param -> (n, param)) func.S.typedParams)
    in
    let cursors = List.rev candidates in
    if cursors = [] then None
    else
      let fresh suffix =
        let name = func.S.name ^ suffix in
        (AST.generatedFunctionId name, name)
      in
      let walkId, walkName = fresh "__list_cursor" in
      let slowId, slowName = fresh "__list_tail_walk" in
      let backwardId, backwardName = fresh "__reverse_cursor" in
      let reverseId, reverseName = fresh "__reverse_cursor_entry" in
      let* () =
        if
          List.exists
            (fun name -> StringOrder.Map.mem name ids)
            [ walkName; slowName; backwardName; reverseName ]
        then None
        else Some ()
      in
      let* walk =
        rewriteWorker names defs cursors state false walkId walkName func
      in
      let slow =
        {
          func with
          S.id = slowId;
          name = slowName;
          blocks =
            S.LabelMap.map
              (fun block ->
                {
                  block with
                  S.operations =
                    List.map
                      (function
                        | result, A.Call (target, args) when target = func.S.id
                          ->
                            (result, A.Call (slowId, args))
                        | op -> op)
                      block.S.operations;
                })
              func.S.blocks;
        }
      in
      let* entry =
        makeEntry ids cursors false func.S.id func.S.name walk slow func
      in
      let reverse =
        if
          List.for_all
            (fun c ->
              M.find_opt c.source func.S.freshValueTypes
              = Some (AST.TList AST.TInt64))
            cursors
        then
          let* backward =
            rewriteWorker names defs cursors state true backwardId backwardName
              func
          in
          let* reverseEntry =
            makeEntry ids cursors true reverseId reverseName backward slow func
          in
          Some (reverseEntry, backward)
        else None
      in
      Some { walk; reverse; slow; entry; cursors }

let fuseReversals names plans (func : S.functionDef) =
  let uses = lazy (SSAOptimization.useCounts func) in
  let rewrite block =
    let rec visit removed seen rev = function
      | [] ->
          List.rev rev
          |> List.filter (fun (id, _) -> not (Values.mem id removed))
      | ((id, A.Call (target, args)) as binding) :: rest -> (
          match
            Option.bind (F.tryFind target plans) (fun plan ->
                Option.map
                  (fun (entry, _) -> (plan.cursors, entry))
                  plan.reverse)
          with
          | Some (cursors, entry) ->
              let choices =
                List.mapi
                  (fun index arg ->
                    if not (List.exists (fun c -> c.argument = index) cursors)
                    then Some (arg, None)
                    else
                      match arg with
                      | A.Var result
                        when M.find_opt result (Lazy.force uses) = Some 1 ->
                          Option.map
                            (fun original -> (original, Some result))
                            (M.find_opt result seen)
                      | _ -> None)
                  args
              in
              let values = List.filter_map Fun.id choices in
              let consumed = List.filter_map snd values in
              let distinct = Values.of_list consumed in
              let notRetained =
                List.for_all
                  (fun (arg, removed) ->
                    Option.is_some removed
                    || Values.is_empty
                         (Values.inter distinct
                            (ANFEffects.addAtomUse arg Values.empty)))
                  values
              in
              if
                List.length values = List.length args
                && List.length consumed = List.length cursors
                && List.length consumed = Values.cardinal distinct
                && notRetained
              then
                visit
                  (Values.union distinct removed)
                  seen
                  ((id, A.Call (entry.S.id, List.map fst values)) :: rev)
                  rest
              else visit removed seen (binding :: rev) rest
          | None ->
              let seen =
                match args with
                | [ source ] when isReverse names target -> M.add id source seen
                | _ -> seen
              in
              visit removed seen (binding :: rev) rest)
      | binding :: rest -> visit removed seen (binding :: rev) rest
    in
    {
      block with
      S.operations = visit Values.empty M.empty [] block.S.operations;
    }
  in
  { func with S.blocks = S.LabelMap.map rewrite func.S.blocks }

let lower ids names functions =
  let plans =
    List.fold_left
      (fun plans (func : S.functionDef) ->
        match plan ids names func with
        | Some p -> F.add func.S.id p plans
        | None -> plans)
      F.empty functions
  in
  if F.isEmpty plans then (functions, [])
  else
    let functions =
      List.map
        (fun (func : S.functionDef) ->
          match F.tryFind func.S.id plans with
          | Some plan -> plan.entry
          | None -> fuseReversals names plans func)
        functions
    in
    let referenced = SSACallGraph.referencesFromFunctions functions in
    let workers =
      F.values plans |> List.of_seq
      |> List.concat_map (fun p ->
          p.walk :: p.slow
          ::
          (match p.reverse with
          | Some (entry, worker)
            when SpecializationIdentity.FunctionSet.mem entry.S.id referenced ->
              [ entry; worker ]
          | _ -> []))
    in
    (functions, workers)
