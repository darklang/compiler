(* SSAListCursors.ml - Virtualize successive list tails in recursive walks. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap
module F = FunctionIdMap
module Values = ANFEffects.TempSet

let ( let* ) = Option.bind
let word n = A.IntLiteral (A.Int64 n)
let var id = A.Var id

let hasOperation predicate (func : S.functionDef) =
  S.LabelMap.exists
    (fun _ block -> List.exists (fun (_, op) -> predicate op) block.S.operations)
    func.S.blocks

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

type cursorEntry = {
  entry : S.functionDef;
  workers : S.functionDef list;
  vectorDispatch : AST.functionId option;
}

type plan = {
  forward : cursorEntry;
  reverse : cursorEntry option;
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

let rewriteWorker names defs cursors state backwards drop id name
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
  let returned =
    match drop with
    | None -> Values.empty
    | Some _ ->
        S.LabelMap.fold
          (fun _ block returned ->
            match block.S.terminator with
            | S.Return (A.Var result) -> Values.add result returned
            | _ -> returned)
          func.S.blocks Values.empty
  in
  let forbidden =
    M.fold
      (fun id op values ->
        match op with
        | A.TupleAlloc fields
          when not (Values.mem id returned)
               && List.exists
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
    | A.TupleAlloc fields
      when block.S.terminator = S.Return (var result)
           && List.exists (fun field -> Option.is_some (cursorOf field)) fields ->
        let* drop = drop in
        let materialize current field =
          let* fields, ops, state = current in
          match cursorOf field with
          | Some c ->
              let ((suffix, _) as op), state =
                bind (A.Call (drop, [ var c.source; var c.index ]))
                  (AST.TList AST.TInt64) state
              in
              Some (var suffix :: fields, op :: ops, state)
          | None when plainArgs [ field ] -> Some (field :: fields, ops, state)
          | _ -> None
        in
        let* fields, ops, state =
          List.fold_left materialize (Some ([], [], state)) fields
        in
        Some ((result, A.TupleAlloc (List.rev fields)) :: ops, state)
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
        let* operations, state =
          List.fold_left
            (fun current binding ->
              let* ops, state = current in
              let* rewritten, state = rewrite block state binding in
              Some (rewritten @ ops, state))
            (Some ([], state))
            block.S.operations
        in
        let* terminator, operations, state =
          match block.S.terminator with
          | S.Return value when not (allowed (termUses block.S.terminator)) ->
              let* drop = drop in
              let* c = cursorOf value in
              let ((suffix, _) as materialize), state =
                bind (A.Call (drop, [ var c.source; var c.index ]))
                  (AST.TList AST.TInt64) state
              in
              Some (S.Return (var suffix), materialize :: operations, state)
          | term when allowed (termUses term) -> Some (term, operations, state)
          | _ -> None
        in
        Some
          ( S.LabelMap.add label
              { block with S.operations = List.rev operations; terminator }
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

let path label operations terminator : S.block =
  { S.label; parameters = []; operations; terminator }

(* Match the vector root layout in Stdlib.List.__vectorRoot. One descent
   supplies the raw leaf for up to 32 adjacent slots. The worker keeps the
   original list as a borrowed parameter across every backedge. *)
let vectorLeaf leafAt root slot state =
  let ((tree, _) as treeOp), state =
    bind (A.RawGet (root, word 16L, None)) AST.TInt64 state
  in
  let ((node, _) as nodeOp), state =
    bind (A.ListToRawPtr (var tree)) AST.TInternalRawPtr state
  in
  let ((shift, _) as shiftOp), state =
    bind (A.RawGet (root, word 24L, Some AST.TInt64)) AST.TInt64 state
  in
  let ((leaf, _) as leafOp), state =
    bind
      (A.Call (leafAt, [ var node; var shift; slot ]))
      AST.TInternalRawPtr state
  in
  (leaf, [ treeOp; nodeOp; shiftOp; leafOp ], state)

let vectorWorker leafAt cursor element backwards id name (walk : S.functionDef)
    =
  let leaf, state = fresh AST.TInternalRawPtr (builder walk) in
  let rewrite state ((result, operation) as binding) =
    match operation with
    | A.Call (target, [ source; index ])
    | A.BorrowedCall (target, [ source; index ])
      when target = cursor.read
           && source = var cursor.source
           && index = var cursor.index ->
        let ((lane, _) as laneOp), state =
          bind (A.Prim (A.BitAnd, index, word 31L)) AST.TInt64 state
        in
        let ((offset, _) as offsetOp), state =
          bind (A.Prim (A.Mul, var lane, word 8L)) AST.TInt64 state
        in
        let ((address, _) as addressOp), state =
          bind (A.Prim (A.Add, var offset, word 8L)) AST.TInt64 state
        in
        ( state,
          [
            laneOp;
            offsetOp;
            addressOp;
            (result, A.RawGet (var leaf, var address, Some element));
          ] )
    | _ -> (state, [ binding ])
  in
  let recursive (_, operation) =
    match operation with A.Call (target, _) -> target = walk.S.id | _ -> false
  in
  let firstNewLabel =
    match S.LabelMap.max_binding_opt walk.S.blocks with
    | Some (S.Label id, _) -> id + 1
    | None -> Crash.crash "Vector cursor has no entry block"
  in
  let* blocks, state, _ =
    S.LabelMap.fold
      (fun label block current ->
        let* blocks, state, next = current in
        let state, operations =
          List.fold_left_map rewrite state block.S.operations
        in
        let operations = List.concat operations in
        match List.rev operations with
        | (result, A.Call (target, args)) :: rest
          when target = walk.S.id && block.S.terminator = S.Return (var result)
          -> (
            match List.rev args with
            | remaining :: slot :: _ when not (List.exists recursive rest) ->
                let ((lane, _) as laneOp), state =
                  bind (A.Prim (A.BitAnd, slot, word 31L)) AST.TInt64 state
                in
                let ((boundary, _) as boundaryOp), state =
                  let firstLane = if backwards then 31L else 0L in
                  bind (A.Prim (A.Eq, var lane, word firstLane)) AST.TBool state
                in
                let ((nonempty, _) as nonemptyOp), state =
                  bind (A.Prim (A.Neq, remaining, word 0L)) AST.TBool state
                in
                let ((reload, _) as reloadOp), state =
                  bind
                    (A.Prim (A.And, var boundary, var nonempty))
                    AST.TBool state
                in
                let ((root, _) as rootOp), state =
                  bind
                    (A.ListToRawPtr (var cursor.source))
                    AST.TInternalRawPtr state
                in
                let newLeaf, loads, state =
                  vectorLeaf leafAt (var root) slot state
                in
                let nextLeaf, state = fresh AST.TInternalRawPtr state in
                let refresh = S.Label next
                and reuse = S.Label (next + 1)
                and invoke = S.Label (next + 2) in
                let blocks =
                  blocks
                  |> S.LabelMap.add label
                       {
                         block with
                         S.operations =
                           List.rev rest
                           @ [ laneOp; boundaryOp; nonemptyOp; reloadOp ];
                         terminator = S.Branch (var reload, refresh, reuse);
                       }
                  |> S.LabelMap.add refresh
                       (path refresh (rootOp :: loads)
                          (S.Jump (invoke, [ var newLeaf ])))
                  |> S.LabelMap.add reuse
                       (path reuse [] (S.Jump (invoke, [ var leaf ])))
                  |> S.LabelMap.add invoke
                       {
                         S.label = invoke;
                         parameters =
                           [ { A.id = nextLeaf; typ = AST.TInternalRawPtr } ];
                         operations =
                           [ (result, A.Call (id, args @ [ var nextLeaf ])) ];
                         terminator = S.Return (var result);
                       }
                in
                Some (blocks, state, next + 3)
            | _ -> None)
        | _ when not (List.exists recursive operations) ->
            Some
              ( S.LabelMap.add label { block with S.operations } blocks,
                state,
                next )
        | _ -> None)
      walk.S.blocks
      (Some (S.LabelMap.empty, state, firstNewLabel))
  in
  Some
    {
      walk with
      S.id;
      name;
      blocks;
      freshValueTypes = state.types;
      typedParams =
        walk.S.typedParams @ [ { A.id = leaf; typ = AST.TInternalRawPtr } ];
    }

(* Keep the bounded worker's entry unchanged. Only its long-input fallback
   checks the representation. A skew digit may still have a vector suffix. *)
let vectorFallback ids cursors backwards (walk : S.functionDef)
    (slow : S.functionDef) =
  let* cursor = match cursors with [ cursor ] -> Some cursor | _ -> None in
  let* element =
    match M.find_opt cursor.source walk.S.freshValueTypes with
    | Some (AST.TList ((AST.TInt64 | AST.TFloat64) as element)) -> Some element
    | _ -> None
  in
  let* leafAt = resolve ids "Darklang.Stdlib.List.__vectorLeafAt" in
  let* reverse =
    if backwards then
      Option.map Option.some (resolve ids "Darklang.Stdlib.List.reverse_i64")
    else Some None
  in
  let workerName = walk.S.name ^ "_vector" in
  (* MIR reserves the worker's _entry suffix for its internal entry block. *)
  let name = workerName ^ "_dispatch" in
  if StringOrder.Map.mem name ids || StringOrder.Map.mem workerName ids then
    None
  else
    let id = AST.generatedFunctionId name in
    let workerId = AST.generatedFunctionId workerName in
    let* worker =
      vectorWorker leafAt cursor element backwards workerId workerName walk
    in
    let source = var cursor.source in
    let state = builder slow in
    let ((tag, _) as tagOp), state =
      bind (A.Prim (A.BitAnd, source, word 7L)) AST.TInt64 state
    in
    let ((guard, _) as guardOp), state =
      bind (A.Prim (A.Eq, var tag, word 4L)) AST.TBool state
    in
    let ((root, _) as rootOp), state =
      bind (A.ListToRawPtr source) AST.TInternalRawPtr state
    in
    let ((start, _) as startOp), state =
      bind (A.RawGet (var root, word 0L, Some AST.TInt64)) AST.TInt64 state
    in
    let ((length, _) as lengthOp), state =
      bind (A.RawGet (var root, word 8L, Some AST.TInt64)) AST.TInt64 state
    in
    let index, indexOps, state =
      if backwards then
        let ((offset, _) as offsetOp), state =
          bind (A.Prim (A.Sub, var length, word 1L)) AST.TInt64 state
        in
        let ((last, _) as lastOp), state =
          bind (A.Prim (A.Add, var start, var offset)) AST.TInt64 state
        in
        (last, [ offsetOp; lastOp ], state)
      else (start, [], state)
    in
    let leaf, reads, state = vectorLeaf leafAt (var root) (var index) state in
    let args =
      List.map (fun (p : A.typedParam) -> var p.A.id) slow.S.typedParams
    in
    let ((fast, _) as fastOp), state =
      bind
        (A.Call (workerId, args @ [ var index; var length; var leaf ]))
        slow.S.returnType state
    in
    let slowArgs, slowOps, state =
      match reverse with
      | None -> (args, [], state)
      | Some target ->
          let ((result, _) as operation), state =
            bind (A.Call (target, [ source ])) (AST.TList element) state
          in
          ( List.mapi
              (fun n arg -> if n = cursor.argument then var result else arg)
              args,
            [ operation ],
            state )
    in
    let ((fallback, _) as fallbackOp), state =
      bind (A.Call (slow.S.id, slowArgs)) slow.S.returnType state
    in
    let entry = S.Label 0 and vector = S.Label 1 and ordinary = S.Label 2 in
    let blocks =
      S.LabelMap.of_list
        [
          ( entry,
            path entry [ tagOp; guardOp ]
              (S.Branch (var guard, vector, ordinary)) );
          ( vector,
            path vector
              ([ rootOp; startOp; lengthOp ] @ indexOps @ reads @ [ fastOp ])
              (S.Return (var fast)) );
          ( ordinary,
            path ordinary (slowOps @ [ fallbackOp ]) (S.Return (var fallback))
          );
        ]
    in
    Some
      ( { slow with S.id; name; entry; blocks; freshValueTypes = state.types },
        worker )

(* Keep arbitrary long lists off the indexed worker, which descends from the
   root on every element. *)
let makeEntry ids cursors backwards ~reverseOrdinary id name fast slow
    (func : S.functionDef) =
  let ( let* ) = Option.bind in
  let* length = resolve ids "Darklang.Stdlib.List.__length_i64" in
  let* reverse =
    if reverseOrdinary then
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

(* Walk a skew tree in preorder with room for one pending right leaf.
   The phase is the subtree weight, except that 2 denotes the left leaf
   with its sibling pending. On a deeper descent we cannot remember all
   right subtrees. Clear the next digit so that after the bottom pair we
   resume indexed reads from the original list at the current offset. *)
let skewCursor ids cursors (walk : S.functionDef) =
  let* cursor = match cursors with [ cursor ] -> Some cursor | _ -> None in
  (* An any/all worker with multiple exits can stop at the first element.
     Keep its existing path so a short-circuit probe avoids cursor setup. *)
  let returns () =
    S.LabelMap.fold
      (fun _ block returns ->
        match (block.S.terminator, List.rev block.S.operations) with
        | S.Return (A.Var result), (id, A.Call (target, _)) :: _
          when result = id && target = walk.S.id -> returns
        | S.Return _, _ -> returns + 1
        | _ -> returns)
      walk.S.blocks 0
  in
  let* () =
    if walk.S.returnType = AST.TBool && returns () <> 1 then None else Some ()
  in
  let readsCursor = function
    | A.Call (target, [ source; index ])
    | A.BorrowedCall (target, [ source; index ]) ->
        target = cursor.read && source = var cursor.source
        && index = var cursor.index
    | _ -> false
  in
  let* () = if hasOperation readsCursor walk then Some () else None in
  let* element =
    match M.find_opt cursor.source walk.S.freshValueTypes with
    | Some (AST.TList element) -> Some element
    | _ -> None
  in
  let name = walk.S.name ^ "_skew_prefix" in
  let dispatchName = name ^ "_dispatch" in
  if StringOrder.Map.mem name ids || StringOrder.Map.mem dispatchName ids then
    None
  else
    let id = AST.generatedFunctionId name in
    let extra typ state =
      let id, state = fresh typ state in
      ({ A.id; typ }, state)
    in
    let initial = builder walk in
    let digit, state = extra AST.TInt64 initial in
    let node, state = extra AST.TInternalRawPtr state in
    let phase, state = extra AST.TInt64 state in
    let pending, state = extra AST.TInternalRawPtr state in
    let parameter p = var p.A.id in
    let load typ root offset state =
      bind (A.RawGet (root, word offset, Some typ)) typ state
    in
    let taggedPtr source = bind (A.ListToRawPtr source) AST.TInternalRawPtr in
    let prim typ op a b = bind (A.Prim (op, a, b)) typ in
    let enter args source fallback state next =
      let nextDigit = S.Label next and start = S.Label (next + 1) in
      let ((tag, _) as tagOp), state =
        prim AST.TInt64 A.BitAnd source (word 7L) state
      in
      let ((skew, _) as skewOp), state =
        prim AST.TBool A.Eq (var tag) (word 1L) state
      in
      let ((ptr, _) as ptrOp), state = taggedPtr source state in
      let ((weight, _) as weightOp), state =
        load AST.TInt64 (var ptr) 0L state
      in
      let ((tagged, _) as taggedOp), state =
        load AST.TInt64 (var ptr) 16L state
      in
      let ((tree, _) as treeOp), state = taggedPtr (var tagged) state in
      let ((tail, _) as tailOp), state = load AST.TInt64 (var ptr) 24L state in
      let ((result, _) as call), state =
        bind
          (A.Call (id, args @ [ var tail; var tree; var weight; var tree ]))
          walk.S.returnType state
      in
      let blocks =
        [
          ( nextDigit,
            path nextDigit [ tagOp; skewOp ]
              (S.Branch (var skew, start, fallback)) );
          ( start,
            path start
              [ ptrOp; weightOp; taggedOp; treeOp; tailOp; call ]
              (S.Return (var result)) );
        ]
      in
      (nextDigit, blocks, state)
    in
    let nextLabel =
      match S.LabelMap.max_binding_opt walk.S.blocks with
      | Some (S.Label id, _) -> id + 1
      | None -> Crash.crash "Skew prefix cursor has no entry block"
    in
    let blocks, state, _ =
      S.LabelMap.fold
        (fun label block (blocks, state, next) ->
          let operations =
            List.map
              (fun ((result, op) as original) ->
                if readsCursor op then
                  (result, A.RawGet (parameter node, word 0L, Some element))
                else original)
              block.S.operations
          in
          match List.rev operations with
          | (result, A.Call (target, args)) :: rest
            when target = walk.S.id
                 && block.S.terminator = S.Return (var result) ->
              let descend = S.Label next
              and left = S.Label (next + 1)
              and right = S.Label (next + 2)
              and deep = S.Label (next + 3)
              and children = S.Label (next + 4)
              and fallback = S.Label (next + 5) in
              let nextDigit, entryBlocks, state =
                enter args (parameter digit) fallback state (next + 6)
              in
              let ((last, _) as lastOp), state =
                prim AST.TBool A.Eq (parameter phase) (word 1L) state
              in
              let ((sibling, _) as siblingOp), state =
                prim AST.TBool A.Eq (parameter phase) (word 2L) state
              in
              let ((pair, _) as pairOp), state =
                prim AST.TBool A.Eq (parameter phase) (word 3L) state
              in
              let ((half, _) as halfOp), state =
                prim AST.TInt64 A.Shr (parameter phase) (word 1L) state
              in
              let ((leftWord, _) as leftWordOp), state =
                load AST.TInt64 (parameter node) 8L state
              in
              let ((rightWord, _) as rightWordOp), state =
                load AST.TInt64 (parameter node) 16L state
              in
              let ((leftPtr, _) as leftPtrOp), state =
                taggedPtr (var leftWord) state
              in
              let ((rightPtr, _) as rightPtrOp), state =
                taggedPtr (var rightWord) state
              in
              let invoke label setup nextDigit ptr phase pending state =
                let ((id', _) as call), state =
                  bind
                    (A.Call
                       (id, args @ [ nextDigit; ptr; phase; pending ]))
                    walk.S.returnType state
                in
                ( (label, path label (setup @ [ call ]) (S.Return (var id'))),
                  state )
              in
              let leftBlock, state =
                invoke left [ rightWordOp; rightPtrOp ] (parameter digit)
                  (var leftPtr) (word 2L) (var rightPtr) state
              in
              let deepBlock, state =
                invoke deep [ halfOp ] (word 0L) (var leftPtr) (var half)
                  (parameter pending) state
              in
              let rightBlock, state =
                invoke right [] (parameter digit) (parameter pending) (word 1L)
                  (parameter pending) state
              in
              let blocks =
                List.fold_left
                  (fun blocks (label, block) ->
                    S.LabelMap.add label block blocks)
                  blocks
                  ([
                     ( label,
                       {
                         block with
                         S.operations = List.rev rest @ [ lastOp ];
                         terminator = S.Branch (var last, nextDigit, descend);
                       } );
                     ( descend,
                       path descend [ siblingOp ]
                         (S.Branch (var sibling, right, children)) );
                     ( children,
                       path children [ leftWordOp; leftPtrOp; pairOp ]
                         (S.Branch (var pair, left, deep)) );
                     deepBlock;
                     leftBlock;
                     rightBlock;
                     ( fallback,
                       path fallback
                         [ (result, A.Call (walk.S.id, args)) ]
                         (S.Return (var result)) );
                   ]
                  @ entryBlocks)
              in
              (blocks, state, next + 8)
          | _ ->
              ( S.LabelMap.add label { block with S.operations } blocks,
                state,
                next ))
        walk.S.blocks
        (S.LabelMap.empty, state, nextLabel)
    in
    let worker =
      {
        walk with
        S.id;
        name;
        blocks;
        freshValueTypes = state.types;
        typedParams = walk.S.typedParams @ [ digit; node; phase; pending ];
      }
    in
    let args = List.map parameter walk.S.typedParams in
    let fallback = S.Label 2 in
    let entry, blocks, state =
      enter args (var cursor.source) fallback initial 0
    in
    let ((result, _) as call), state =
      bind (A.Call (walk.S.id, args)) walk.S.returnType state
    in
    let blocks =
      S.LabelMap.of_list
        ((fallback, path fallback [ call ] (S.Return (var result))) :: blocks)
    in
    let dispatch =
      {
        walk with
        S.id = AST.generatedFunctionId dispatchName;
        name = dispatchName;
        entry;
        blocks;
        freshValueTypes = state.types;
      }
    in
    Some (dispatch, worker)

let cursorEntry ids cursors backwards id name fast slow otherWorkers func =
  let fallback, reverseOrdinary, vectorWorkers, vectorDispatch =
    match vectorFallback ids cursors backwards fast slow with
    | Some (dispatch, worker) ->
        (dispatch, false, [ dispatch; worker ], Some dispatch.S.id)
    | None -> (slow, backwards, [], None)
  in
  let fastEntry, skewWorkers =
    match if backwards then None else skewCursor ids cursors fast with
    | Some (dispatch, worker) -> (dispatch, [ dispatch; worker ])
    | None -> (fast, [])
  in
  let* entry =
    makeEntry ids cursors backwards ~reverseOrdinary id name fastEntry fallback
      func
  in
  Some
    {
      entry;
      workers = (fast :: otherWorkers) @ vectorWorkers @ skewWorkers;
      vectorDispatch;
    }

let plan ~includeUserFunctions ~hasReverse ids names (func : S.functionDef) =
  (* The entry keeps its original signature even for separately compiled
     library functions. Limit worker duplication there to string scans,
     where each materialized tail can own managed payloads. *)
  let library = String.starts_with ~prefix:"Darklang.Stdlib." func.S.name in
  let eligible element =
    if library then element = AST.TString || element = AST.TChar
    else includeUserFunctions
  in
  if
    S.LabelMap.cardinal func.S.blocks > 24
    || not
         (List.exists
            (fun (p : A.typedParam) ->
              match p.A.typ with
              | AST.TList element -> eligible element
              | _ -> false)
            func.S.typedParams)
  then None
  else
    let recursive =
      S.LabelMap.fold
        (fun _ block args ->
          List.fold_left
            (fun args -> function
              | _, A.Call (target, call) when target = func.S.id -> call :: args
              | _ -> args)
            args block.S.operations)
        func.S.blocks []
    in
    let* () = if recursive = [] then None else Some () in
    let defs = definitions func in
    let candidates, state =
      List.fold_left
        (fun (cursors, state) (argument, (p : A.typedParam)) ->
          match p.A.typ with
          | AST.TList element
            when eligible element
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
      let reverseId, reverseName = fresh "__reverse_cursor_dispatch" in
      let* () =
        if
          List.exists
            (fun name -> StringOrder.Map.mem name ids)
            [ walkName; slowName; backwardName; reverseName ]
        then None
        else Some ()
      in
      let drop =
        match cursors with
        | [ cursor ]
          when M.find_opt cursor.source func.S.freshValueTypes
               = Some (AST.TList AST.TInt64) ->
            resolve ids "Darklang.Stdlib.List.__dropInt64"
        | _ -> None
      in
      let* walk =
        rewriteWorker names defs cursors state false drop walkId walkName func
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
      let* forward =
        cursorEntry ids cursors false func.S.id func.S.name walk slow [ slow ]
          func
      in
      let reverse =
        if
          List.for_all
            (fun c ->
              M.find_opt c.source func.S.freshValueTypes
              = Some (AST.TList AST.TInt64))
            cursors
          && Lazy.force hasReverse
        then
          let* backward =
            rewriteWorker names defs cursors state true None backwardId
              backwardName func
          in
          cursorEntry ids cursors true reverseId reverseName backward slow []
            func
        else None
      in
      Some { forward; reverse; cursors }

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
                  (fun reverse -> (plan.cursors, reverse.entry))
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

type stringPlan = {
  walk : S.functionDef;
  countClusters : AST.functionId option;
  companions : S.functionDef list;
}

(* When a helper returns a string and an unconsumed suffix, all its return
   paths must produce that pair or forward one unchanged. Follow block
   parameters back to the incoming values before changing the tuple layout. *)
let stringReturnTuples defs (func : S.functionDef) =
  let incoming =
    S.LabelMap.fold
      (fun _ block incoming ->
        match block.S.terminator with
        | S.Jump (label, args) -> (
            match S.LabelMap.find_opt label func.S.blocks with
            | Some target when List.length args = List.length target.S.parameters ->
                List.fold_left2
                  (fun incoming parameter arg ->
                    M.update parameter.A.id
                      (fun previous -> Some (arg :: Option.value ~default:[] previous))
                      incoming)
                  incoming target.S.parameters args
            | _ -> incoming)
        | _ -> incoming)
      func.S.blocks M.empty
  in
  let rec follow seen = function
    | A.Var id when Values.mem id seen -> Some seen
    | A.Var id -> (
        let seen = Values.add id seen in
        match M.find_opt id defs with
        | Some (A.Atom value | A.TypedAtom (value, _)) -> follow seen value
        | Some (A.TupleAlloc [ _; _ ] | A.RuntimeError _ | A.RuntimeErrorString _) ->
            Some seen
        | Some (A.Call (target, _)) when target = func.S.id -> Some seen
        | None ->
            let* args = M.find_opt id incoming in
            List.fold_left
              (fun seen arg -> let* seen = seen in follow seen arg)
              (Some seen) args
        | _ -> None)
    | _ -> None
  in
  S.LabelMap.fold
    (fun _ block seen ->
      let* seen = seen in
      match block.S.terminator with
      | S.Return value -> follow seen value
      | _ -> Some seen)
    func.S.blocks (Some Values.empty)

(* A sole String.toList consumer can carry the byte offset of each virtual
   cons cell. A lookahead match advances to the next grapheme just like tail,
   including CRLF and multi-codepoint clusters. Any escaping list rejects
   the worker, so the ordinary function can still accept real lists. *)
let rec stringWorker ~returnsSuffix ids names functions clusterEnd byteSlice
    countClusters argument source (func : S.functionDef) =
  let suffix = if returnsSuffix then "__string_suffix_" else "__string_cursor_" in
  let name = func.S.name ^ suffix ^ string_of_int argument in
  if
    StringOrder.Map.mem name ids
    || S.LabelMap.cardinal func.S.blocks > 160
    || not
         (S.LabelMap.exists
            (fun _ block ->
              List.exists
                (function
                  | _, A.Call (target, _) -> target = func.S.id | _ -> false)
                block.S.operations)
            func.S.blocks)
  then None
  else
    let id = AST.generatedFunctionId name in
    let defs = definitions func in
    let index, state = fresh AST.TInt64 (builder func) in
    let length, state = fresh AST.TInt64 state in
    let state = { state with types = M.add source AST.TString state.types } in
    let* outputTuples =
      if returnsSuffix then stringReturnTuples defs func else Some Values.empty
    in
    let returnType =
      if returnsSuffix then AST.TTuple [ AST.TString; AST.TInt64 ]
      else func.S.returnType
    in
    let state =
      { state with types = Values.fold (fun id -> M.add id returnType) outputTuples state.types }
    in
    let rec position nested value =
      match origin defs value with
      | A.Var root when root = source -> Some (index, Some 0)
      | A.Var tail -> (
          match M.find_opt tail defs with
          | Some (A.Call (target, [ value ]))
            when hasName names "Darklang.Stdlib.List.__tail_i64" target ->
              Option.map
                (fun (_, depth) -> (tail, Option.map succ depth))
                (position nested value)
          | Some (A.TupleGet (tuple, 1)) -> (
              match origin defs tuple with
              | A.Var result when M.mem result nested -> Some (tail, None)
              | _ -> None)
          | _ -> None)
      | _ -> None
    in
    (* Limit cursors crossing helper calls to one level. A companion may
       recurse over its suffix, but cannot introduce another companion. *)
    let nested =
      if returnsSuffix then M.empty
      else
        M.fold
          (fun result operation nested ->
            let call =
              match operation with
              | A.Call (target, args) when target <> func.S.id ->
                  let* helper = F.tryFind target functions in
                  if helper.S.returnType <> AST.TTuple [ AST.TString; AST.TList AST.TChar ]
                  then None
                  else (
                    match List.filter_map
                            (fun (i, arg) ->
                              Option.map (fun pos -> (i, pos)) (position M.empty arg))
                            (List.mapi (fun i arg -> (i, arg)) args)
                    with
                    | [ (arg, (offset, depth)) ] ->
                        let* param = List.nth_opt helper.S.typedParams arg in
                        let* plan =
                          stringWorker ~returnsSuffix:true ids names functions clusterEnd byteSlice
                            countClusters arg param.A.id helper
                        in
                        Some (arg, offset, depth, plan)
                    | _ -> None)
              | _ -> None
            in
            match call with Some call -> M.add result call nested | None -> nested)
          defs M.empty
    in
    let position = position nested in
    let nestedTuple value =
      match origin defs value with A.Var id -> M.mem id nested | _ -> false
    in
    let virtualValues =
      M.fold
        (fun temp _ set ->
          if Option.is_some (position (var temp)) then Values.add temp set
          else set)
        defs (Values.singleton source)
    in
    (* Tuple-pattern lowering can put the list into a tuple used only for
       projections. Drop that container along with the virtual list. *)
    let patternTuples =
      M.fold
        (fun id op tuples ->
          match op with
          | A.TupleAlloc fields
            when List.exists (fun field -> Option.is_some (position field)) fields ->
              Values.add id tuples
          | _ -> tuples)
        defs Values.empty
    in
    let patternTuple atom =
      match origin defs atom with
      | A.Var id when Values.mem id patternTuples -> Some id
      | _ -> None
    in
    let usedTuples used current =
      Values.fold
        (fun id used ->
          match patternTuple (var id) with
          | Some id -> Values.add id used
          | None -> used)
        current used
    in
    let opaqueTuples =
      S.LabelMap.fold
        (fun _ block used ->
          List.fold_left
            (fun used (_, op) ->
              match op with
              | A.Atom _ | A.TypedAtom _ | A.TupleGet _ -> used
              | _ -> usedTuples used (ANFEffects.cexprTempUses op))
            (usedTuples used (termUses block.S.terminator))
            block.S.operations)
        func.S.blocks Values.empty
    in
    let projectionOnly atom =
      match patternTuple atom with Some id -> not (Values.mem id opaqueTuples) | None -> false
    in
    let headPosition atom =
      match origin defs atom with
      | A.Var head -> (
          match M.find_opt head defs with
          | Some (A.BorrowedCall (target, [ list ]))
            when hasName names "Darklang.Stdlib.List.__headUnsafe_i64" target ->
              Option.map (fun (offset, _) -> (head, offset)) (position list)
          | _ -> None)
      | _ -> None
    in
    let asciiComparison = function
      | A.CanonicalBufferEq (MemoryModel.GraphemeCluster, left, right) ->
          let candidate value = function
            | A.StringLiteral text when String.length text = 1 ->
                let byte = Char.code text.[0] in
                if byte < 128 then
                  Option.map (fun (head, offset) -> (head, offset, byte))
                    (headPosition value)
                else None
            | _ -> None
          in
          (match candidate left right with
          | Some _ as result -> result
          | None -> candidate right left)
      | _ -> None
    in
    (* A head used only in single-byte equality tests needs its source
       span, not an allocated grapheme. A jump or an opaque user still
       needs the ordinary value. *)
    let asciiHeads, realHeads =
      let markReal uses real =
        Values.fold
          (fun id real ->
            match headPosition (var id) with
            | Some (head, _) -> Values.add head real
            | None -> real)
          uses real
      in
      S.LabelMap.fold
        (fun _ block (ascii, real) ->
          List.fold_left
            (fun (ascii, real) (_, op) ->
              match op with
              | A.Atom _ | A.TypedAtom _ -> (ascii, real)
              | _ -> (
                  match asciiComparison op with
                  | Some (head, _, _) -> (Values.add head ascii, real)
                  | None -> (ascii, markReal (ANFEffects.cexprTempUses op) real)))
            (ascii, markReal (termUses block.S.terminator) real)
            block.S.operations)
        func.S.blocks (Values.empty, Values.empty)
    in
    let asciiHeads = Values.diff asciiHeads realHeads in
    let readsLength target =
      hasName names "Darklang.Stdlib.List.__length_i64" target
      || hasName names "Darklang.Stdlib.List.__length_char" target
    in
    (* Fixed-length list patterns may check cardinality before reading a
       head. Count the input once only when the consumer needs that fact. *)
    let needsCount =
      M.exists
        (fun _ -> function
          | A.Call (target, [ list ]) | A.BorrowedCall (target, [ list ]) ->
              readsLength target && Option.is_some (position list)
          | _ -> false)
        defs
    in
    let* countClusters, remaining, state =
      if needsCount then
        let* countClusters = countClusters in
        let remaining, state = fresh AST.TInt64 state in
        Some (Some countClusters, Some remaining, state)
      else Some (None, None, state)
    in
    let countAt offset depth count state =
      match depth with
      | Some 0 -> Some (var count, [], state)
      | Some depth ->
          let ((rest, _) as subtract), state =
            bind (A.Prim (A.Sub, var count, word (Int64.of_int depth)))
              AST.TInt64 state
          in
          let ((negative, _) as compare), state =
            bind (A.Prim (A.Lt, var rest, word 0L)) AST.TBool state
          in
          let ((size, _) as clamp), state =
            bind (A.IfValue (var negative, word 0L, var rest)) AST.TInt64 state
          in
          Some (var size, [ subtract; compare; clamp ], state)
      | None ->
          let* counter = countClusters in
          let ((size, _) as operation), state =
            bind (A.Call (counter, [ var source; var offset; var length; word 0L ]))
              AST.TInt64 state
          in
          Some (var size, [ operation ], state)
    in
    let noNested uses =
      not (Values.exists (fun id -> nestedTuple (var id)) uses)
    in
    let plain uses =
      Values.is_empty (Values.inter uses virtualValues)
      && Values.is_empty (Values.inter uses outputTuples)
      && noNested uses
    in
    let plainAtom value = plain (ANFEffects.addAtomUse value Values.empty) in
    let advance ends offset state =
      match M.find_opt offset ends with
      | Some next -> (next, [], ends, state)
      | None ->
          let ((next, _) as operation), state =
            bind
              (A.Call (clusterEnd, [ var source; var offset; var length ]))
              AST.TInt64 state
          in
          (next, [ operation ], M.add offset next ends, state)
    in
    let rewrite block ends state ((result, operation) as binding) =
      let keep () =
        if plain (ANFEffects.cexprTempUses operation) then
          Some ([ binding ], ends, state)
        else None
      in
      match operation with
      | A.CanonicalBufferEq (MemoryModel.GraphemeCluster, _, _) -> (
          match asciiComparison operation with
          | Some (head, offset, byte) when Values.mem head asciiHeads ->
              let next, operations, ends, state = advance ends offset state in
              let ((size, _) as sizeOp), state =
                bind (A.Prim (A.Sub, var next, var offset)) AST.TInt64 state
              in
              let ((single, _) as singleOp), state =
                bind (A.Prim (A.Eq, var size, word 1L)) AST.TBool state
              in
              let ((ptr, _) as pointerOp), state =
                bind (A.StringToRawPtr (var source)) AST.TInternalRawPtr state
              in
              let ((index, _) as indexOp), state =
                bind (A.Prim (A.Add, var offset, word 16L)) AST.TInt64 state
              in
              let ((actual, _) as loadOp), state =
                bind (A.RawGetByte (var ptr, var index)) AST.TInt64 state
              in
              let ((equal, _) as equalOp), state =
                bind (A.Prim (A.Eq, var actual, word (Int64.of_int byte)))
                  AST.TBool state
              in
              let result = (result, A.Prim (A.And, var single, var equal)) in
              Some
                ( operations @ [ sizeOp; singleOp; pointerOp; indexOp; loadOp; equalOp; result ],
                  ends, state )
          | _ -> keep ())
      | A.Call (_, args) when M.mem result nested ->
          let* arg, offset, depth, plan = M.find_opt result nested in
          if not (List.for_all Fun.id
                    (List.mapi (fun i value -> i = arg || plainAtom value) args))
          then None
          else
            let args = List.mapi (fun i value -> if i = arg then var source else value) args in
            let args = args @ [ var offset; var length ] in
            let* args, setup, state =
              match plan.countClusters with
              | None -> Some (args, [], state)
              | Some counter -> (
                  match remaining with
                  | Some count ->
                      let* size, setup, state = countAt offset depth count state in
                      Some (args @ [ size ], setup, state)
                  | None ->
                      let ((size, _) as countOp), state =
                        bind (A.Call (counter, [ var source; var offset; var length; word 0L ]))
                          AST.TInt64 state
                      in
                      Some (args @ [ var size ], [ countOp ], state))
            in
            let state = { state with types = M.add result plan.walk.S.returnType state.types } in
            Some (setup @ [ (result, A.Call (plan.walk.S.id, args)) ], ends, state)
      | (A.Atom value | A.TypedAtom (value, _)) when nestedTuple value ->
          let typ = AST.TTuple [ AST.TString; AST.TInt64 ] in
          let state = { state with types = M.add result typ state.types } in
          Some ([ (result, A.TypedAtom (value, typ)) ], ends, state)
      | A.TupleGet (tuple, field) when nestedTuple tuple ->
          let typ = if field = 1 then AST.TInt64 else AST.TString in
          let state = { state with types = M.add result typ state.types } in
          Some ([ binding ], ends, state)
      | A.TupleAlloc _ when projectionOnly (var result) -> Some ([], ends, state)
      | (A.Atom _ | A.TypedAtom _) when projectionOnly (var result) ->
          Some ([], ends, state)
      | A.TupleGet (tuple, _) when projectionOnly tuple ->
          if Values.mem result virtualValues then Some ([], ends, state)
          else Some ([ (result, A.Atom (origin defs (var result))) ], ends, state)
      | A.TupleAlloc [ text; tail ] when Values.mem result outputTuples ->
          let* offset, _ = position tail in
          if plainAtom text then Some ([ (result, A.TupleAlloc [ text; var offset ]) ], ends, state)
          else None
      | A.TypedAtom (tuple, _) when Values.mem result outputTuples ->
          Some ([ (result, A.TypedAtom (tuple, returnType)) ], ends, state)
      | A.Call (target, args) when target = func.S.id ->
          let* tail = List.nth_opt args argument in
          let* offset, depth = position tail in
          if
            offset = index
            || not (S.returnsValue func.S.blocks block result)
            || not
                 (List.for_all Fun.id
                    (List.mapi
                       (fun n arg -> n = argument || plainAtom arg)
                       args))
          then None
          else
            let args =
              List.mapi
                (fun n arg -> if n = argument then var source else arg)
                args
            in
            let args = args @ [ var offset; var length ] in
            let* args, setup, state =
              match remaining with
              | None -> Some (args, [], state)
              | Some count ->
                  let* size, setup, state = countAt offset depth count state in
                  Some (args @ [ size ], setup, state)
            in
            Some (setup @ [ (result, A.Call (id, args)) ], ends, state)
      | (A.Call (target, [ list ]) | A.BorrowedCall (target, [ list ]))
        when readsLength target -> (
          match position list with
          | None -> keep ()
          | Some (offset, depth) ->
              let* count = remaining in
              let* size, setup, state = countAt offset depth count state in
              Some (setup @ [ (result, A.Atom size) ], ends, state))
      | A.Call (target, [ list ])
        when hasName names "Darklang.Stdlib.List.__tail_i64" target -> (
          match position list with
          | None -> keep ()
          | Some (offset, _) ->
              let next, operations, ends, state = advance ends offset state in
              let state =
                { state with types = M.add result AST.TInt64 state.types }
              in
              Some (operations @ [ (result, A.Atom (var next)) ], ends, state))
      | A.BorrowedCall (target, [ list ])
        when hasName names "Darklang.Stdlib.List.__headUnsafe_i64" target -> (
          match position list with
          | None -> keep ()
          | Some _ when Values.mem result asciiHeads -> Some ([], ends, state)
          | Some (offset, _) ->
              let next, operations, ends, state = advance ends offset state in
              let ((slice, _) as load), state =
                bind
                  (A.Call (byteSlice, [ var source; var offset; var next ]))
                  AST.TString state
              in
              let state =
                { state with types = M.add result AST.TChar state.types }
              in
              Some
                ( operations
                  @ [ load; (result, A.TypedAtom (var slice, AST.TChar)) ],
                  ends,
                  state ))
      | A.Prim (((A.Eq | A.Neq) as comparison), value, A.IntLiteral (A.Int64 0L))
      | A.Prim (((A.Eq | A.Neq) as comparison), A.IntLiteral (A.Int64 0L), value)
        -> (
          match position value with
          | Some (offset, _) ->
              Some
                ( [ (result, A.Prim (comparison, var offset, var length)) ],
                  ends,
                  state )
          | None -> keep ())
      | (A.Atom _ | A.TypedAtom _)
        when Values.mem result virtualValues
             || Option.exists
                  (fun (head, _) -> Values.mem head asciiHeads)
                  (headPosition (var result)) ->
          Some ([], ends, state)
      | _ -> keep ()
    in
    let* blocks, state =
      S.LabelMap.fold
        (fun label block current ->
          let* blocks, state = current in
          let safeTerminator =
            match block.S.terminator with
            | S.Return (A.Var id) when Values.mem id outputTuples -> true
            | S.Jump (label, args) -> (
                match S.LabelMap.find_opt label func.S.blocks with
                | Some target when List.length args = List.length target.S.parameters ->
                    List.for_all2
                      (fun parameter arg ->
                        match arg with
                        | A.Var id when Values.mem id outputTuples ->
                            Values.mem parameter.A.id outputTuples
                        | _ -> plainAtom arg)
                      target.S.parameters args
                | _ -> false)
            | terminator -> plain (termUses terminator)
          in
          if not safeTerminator then None
          else
            let* operations, _, state =
              List.fold_left
                (fun current binding ->
                  let* reversed, ends, state = current in
                  let* operations, ends, state =
                    rewrite block ends state binding
                  in
                  Some (List.rev_append operations reversed, ends, state))
                (Some ([], M.empty, state))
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
    let typedParams =
      List.mapi
        (fun n (p : A.typedParam) ->
          if n = argument then { p with A.typ = AST.TString } else p)
        func.S.typedParams
      @ [
          { A.id = index; typ = AST.TInt64 };
          { A.id = length; typ = AST.TInt64 };
        ]
      @ List.map (fun id -> { A.id; typ = AST.TInt64 }) (Option.to_list remaining)
    in
    let walk =
      { func with S.id; name; typedParams; blocks; returnType; freshValueTypes = state.types }
    in
    let companions =
      M.bindings nested
      |> List.map (fun (_, (_, _, _, plan)) -> plan.walk)
      |> List.sort_uniq (fun a b -> AST.compareFunctionId a.S.id b.S.id)
    in
    Some { walk; countClusters; companions }

let fuseStringWalks ids names functions =
  match
    ( resolve ids "Darklang.Stdlib.String.__clusterEnd",
      resolve ids "Darklang.Stdlib.String.__byteSlice" )
  with
  | Some clusterEnd, Some byteSlice ->
      let functionsById =
        lazy
          (F.ofList (List.map (fun (f : S.functionDef) -> (f.S.id, f)) functions))
      in
      let producers =
        List.filter_map (resolve ids)
          [
            "Builtin.stringToList";
            "Darklang.Stdlib.String.toList";
            "Darklang.Stdlib.String.__toList";
          ]
      in
      let producer = function
        | A.Call (target, [ text ]) | A.BorrowedCall (target, [ text ])
          when List.mem target producers ->
            Some text
        | _ -> None
      in
      let rewrite workers (func : S.functionDef) =
        let uses = lazy (SSAOptimization.useCounts func) in
        let blocks, (workers, state) =
          S.LabelMap.fold
            (fun label block (blocks, (workers, state)) ->
              let rec visit workers state produced removed rev = function
                | [] ->
                    let operations =
                      List.filter
                        (fun (id, _) -> not (Values.mem id removed))
                        (List.rev rev)
                    in
                    (operations, workers, state)
                | ((result, operation) as binding) :: rest -> (
                    let fused =
                      let* target, args =
                        match operation with
                        | A.Call (target, args)
                          when target <> func.S.id && not (M.is_empty produced)
                          ->
                            Some (target, args)
                        | _ -> None
                      in
                      let functionsById = Lazy.force functionsById in
                      let* target = F.tryFind target functionsById in
                      let* position, param, list, text =
                        List.find_map Fun.id
                          (List.mapi
                             (fun index -> function
                               | A.Var list
                                 when M.mem list produced
                                      && M.find_opt list (Lazy.force uses)
                                         = Some 1 ->
                                   let* param =
                                     List.nth_opt target.S.typedParams index
                                   in
                                   let* text = M.find_opt list produced in
                                   if param.A.typ = AST.TList AST.TChar then
                                     Some (index, param.A.id, list, text)
                                   else None
                               | _ -> None)
                             args)
                      in
                      let* () =
                        if
                          List.exists
                            Fun.id
                            (List.mapi
                               (fun n arg -> n <> position && arg = var list)
                               args)
                        then None
                        else Some ()
                      in
                      let key = (target.S.id, position) in
                      let worker =
                        match List.assoc_opt key workers with
                        | Some worker -> Some worker
                        | None ->
                            stringWorker ~returnsSuffix:false ids names functionsById clusterEnd byteSlice
                              (resolve ids "Darklang.Stdlib.String.__clusterCountFrom")
                              position param target
                      in
                      let* worker = worker in
                      let ((ptr, _) as loadPtr), state =
                        bind (A.StringToRawPtr text) AST.TInternalRawPtr state
                      in
                      let ((length, _) as loadLength), state =
                        bind
                          (A.RawGet (var ptr, word 8L, Some AST.TInt64))
                          AST.TInt64 state
                      in
                      let args =
                        List.mapi
                          (fun n arg -> if n = position then text else arg)
                          args
                      in
                      let args = args @ [ word 0L; var length ] in
                      let args, setup, state =
                        match worker.countClusters with
                        | None -> (args, [], state)
                        | Some countClusters ->
                            let ((count, _) as loadCount), state =
                              bind
                                (A.Call (countClusters,
                                  [ text; word 0L; var length; word 0L ]))
                                AST.TInt64 state
                            in
                            (args @ [ var count ], [ loadCount ], state)
                      in
                      let call = (result, A.Call (worker.walk.S.id, args)) in
                      let workers =
                        if List.mem_assoc key workers then workers
                        else (key, worker) :: workers
                      in
                      Some (workers, state, list, call :: setup @ [ loadLength; loadPtr ])
                    in
                    match fused with
                    | Some (workers, state, list, revOps) ->
                        visit workers state produced (Values.add list removed)
                          (revOps @ rev) rest
                    | None ->
                        let produced =
                          match producer operation with
                          | Some source -> M.add result source produced
                          | None -> produced
                        in
                        visit workers state produced removed (binding :: rev)
                          rest)
              in
              let operations, workers, state =
                visit workers state M.empty Values.empty [] block.S.operations
              in
              ( S.LabelMap.add label { block with S.operations } blocks,
                (workers, state) ))
            func.S.blocks
            (S.LabelMap.empty, (workers, builder func))
        in
        (workers, { func with S.blocks; freshValueTypes = state.types })
      in
      let rewriteIfNeeded workers func =
        if hasOperation (fun op -> Option.is_some (producer op)) func then
          rewrite workers func
        else (workers, func)
      in
      let workers, functions = List.fold_left_map rewriteIfNeeded [] functions in
      ( functions,
        List.concat_map (fun (_, plan) -> plan.walk :: plan.companions) workers
        |> List.sort_uniq (fun a b -> AST.compareFunctionId a.S.id b.S.id) )
  | _ -> (functions, [])

let lower ~includeUserFunctions ids names functions =
  let functions, stringWorkers =
    if includeUserFunctions then fuseStringWalks ids names functions
    else (functions, [])
  in
  (* Only a unary reverse call can seed fuseReversals. Delay this scan
     until a forward plan actually has a reversible element type. *)
  let hasReverse =
    lazy
      (List.exists
         (hasOperation (function
           | A.Call (target, [ _ ]) -> isReverse names target
           | _ -> false))
         functions)
  in
  let plans =
    List.fold_left
      (fun plans (func : S.functionDef) ->
        match plan ~includeUserFunctions ~hasReverse ids names func with
        | Some p -> F.add func.S.id p plans
        | None -> plans)
      F.empty functions
  in
  let module Exclusions = SpecializationIdentity.FunctionSet in
  if F.isEmpty plans then (functions, stringWorkers, Exclusions.empty)
  else
    let reversePlans = F.exists (fun _ p -> Option.is_some p.reverse) plans in
    let functions =
      List.map
        (fun (func : S.functionDef) ->
          match F.tryFind func.S.id plans with
          | Some plan -> plan.forward.entry
          | None when reversePlans -> fuseReversals names plans func
          | None -> func)
        functions
    in
    let referenced =
      if reversePlans then SSACallGraph.referencesFromFunctions functions
      else Exclusions.empty
    in
    let workers, exclusions =
      let add entry (workers, exclusions) =
        (* The dispatch runs only after the length test fails. Keep its
           register pressure out of the short-list entry. *)
        let exclusions =
          match entry.vectorDispatch with
          | Some id -> Exclusions.add id exclusions
          | None -> exclusions
        in
        (entry.workers @ workers, exclusions)
      in
      List.fold_right
        (fun plan result ->
          let result =
            match plan.reverse with
            | Some reverse when Exclusions.mem reverse.entry.S.id referenced ->
                let workers, exclusions = add reverse result in
                (reverse.entry :: workers, exclusions)
            | _ -> result
          in
          add plan.forward result)
        (List.of_seq (F.values plans))
        ([], Exclusions.empty)
    in
    (functions, stringWorkers @ workers, exclusions)
