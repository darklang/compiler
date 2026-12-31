(* SSAListBounds.ml - Version monotone indexed list loops before inlining. *)

[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap
module F = FunctionIdMap
module Values = ANFEffects.TempSet

let ( let* ) = Option.bind
let int n = A.IntLiteral (A.Int64 n)

let family prefix name =
  name = prefix || String.starts_with ~prefix:(prefix ^ "_") name

type access = Read | Write

let direct = function
  | A.Call (target, args) | A.BorrowedCall (target, args) -> Some (target, args)
  | _ -> None

let body func label = S.LabelMap.find_opt label func.S.blocks

let rec resolve operations = function
  | A.Var id as value -> (
      match M.find_opt id operations with
      | Some (A.Atom atom | A.TypedAtom (atom, _)) -> resolve operations atom
      | _ -> value)
  | atom -> atom

let operations (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block known ->
      List.fold_left
        (fun known (id, operation) -> M.add id operation known)
        known block.S.operations)
    func.S.blocks M.empty

let classify names (func : S.functionDef) =
  let* entry = body func func.S.entry in
  match (entry.S.operations, entry.S.terminator) with
  | ( [
        (result, A.Call (target, args));
        (tag, A.TupleGet (A.Var tested, 0));
        ( condition,
          A.Prim (comparison, A.Var tagValue, A.IntLiteral (A.Int64 testedTag))
        );
      ],
      S.Branch (A.Var branch, yes, no) )
    when result = tested && tag = tagValue && condition = branch
         && (comparison = A.Eq || comparison = A.Neq)
         && (testedTag = 0L || testedTag = 1L)
         && args
            = List.map
                (fun (param : A.typedParam) -> A.Var param.A.id)
                func.S.typedParams -> (
      let* name = F.tryFind target names in
      let successWhenTrue = comparison = A.Eq = (testedTag = 0L) in
      let* success = body func (if successWhenTrue then yes else no) in
      let* fallback = body func (if successWhenTrue then no else yes) in
      let pureExtraction (_, operation) =
        match operation with
        | A.Atom _ | A.TypedAtom _ -> true
        | A.TupleGet (A.Var value, 1) -> value = result
        | _ -> false
      in
      let names = operations func in
      match success.S.terminator with
      | S.Return value when List.for_all pureExtraction success.S.operations
        -> (
          match resolve names value with
          | A.Var payload
            when M.find_opt payload names = Some (A.TupleGet (A.Var result, 1))
            -> (
              match args with
              | [ _; _ ]
                when family "Builtin.listGetAt" name
                     || family "Darklang.Stdlib.List.getAt" name ->
                  Some Read
              | [ list; _; _ ] when family "Darklang.Stdlib.List.setAt" name
                -> (
                  match fallback.S.terminator with
                  | S.Return value
                    when resolve names value = list
                         && List.for_all pureExtraction fallback.S.operations ->
                      Some Write
                  | _ -> None)
              | _ -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

(* A strict upper endpoint may be the length itself when no operation uses
   that endpoint as an index. Steps must be monotone on every recursive edge. *)
type interval = {
  low : A.tempId;
  high : A.tempId;
  inclusive : bool;
  exit : S.label;
}

let interval func exitValue =
  let* entry = body func func.S.entry in
  match (entry.S.operations, entry.S.terminator) with
  | ( [ (condition, A.Prim (op, A.Var left, A.Var right)) ],
      S.Branch (A.Var branch, yes, no) )
    when branch = condition && left <> right ->
      let isExit label =
        match body func label with
        | Some
            {
              S.operations = [];
              parameters = [];
              terminator = S.Return value;
              _;
            } ->
            exitValue value
        | _ -> false
      in
      let order op =
        match op with
        | A.Lt -> Some (left, right, false)
        | A.Lte -> Some (left, right, true)
        | A.Gt -> Some (right, left, false)
        | A.Gte -> Some (right, left, true)
        | _ -> None
      in
      if isExit no then
        Option.map
          (fun (low, high, inclusive) -> { low; high; inclusive; exit = no })
          (order op)
      else if isExit yes then
        let inverse =
          match op with
          | A.Lt -> A.Gte
          | A.Lte -> A.Gt
          | A.Gt -> A.Lte
          | A.Gte -> A.Lt
          | _ -> op
        in
        Option.map
          (fun (low, high, inclusive) -> { low; high; inclusive; exit = yes })
          (order inverse)
      else None
  | _ -> None

let bind expression typ (gen, types) =
  let id, gen = A.freshVar gen in
  ((id, expression), (gen, M.add id typ types))

let guardedEntry func fast slow extra guards state =
  let args =
    List.map (fun (param : A.typedParam) -> A.Var param.A.id) func.S.typedParams
  in
  let ((fastResult, _) as fastCall), state =
    bind (A.Call (fast, args @ extra)) func.S.returnType state
  in
  let ((slowResult, _) as slowCall), (_, freshValueTypes) =
    bind (A.Call (slow, args)) func.S.returnType state
  in
  let entry = S.Label 0 in
  let guardCount = List.length guards in
  let fastLabel = S.Label guardCount and slowLabel = S.Label (guardCount + 1) in
  let path label operations terminator : S.block =
    { S.label; parameters = []; operations; terminator }
  in
  let blocks =
    List.mapi
      (fun index (setup, guard) ->
        let label = S.Label index in
        (label, path label setup (S.Branch (A.Var guard, S.Label (index + 1), slowLabel))))
      guards
    @ [ (fastLabel, path fastLabel [fastCall] (S.Return (A.Var fastResult)));
        (slowLabel, path slowLabel [slowCall] (S.Return (A.Var slowResult))) ]
    |> S.LabelMap.of_list
  in
  { func with S.entry; blocks; freshValueTypes }

let versionedEntry func fast slow extra setup guard state =
  guardedEntry func fast slow extra [ (setup, guard) ] state

let wrapper func fast slow interval bounds =
  let state, lengths =
    List.fold_left_map
      (fun state (list, length, upperUsed) ->
        let binding, state =
          bind (A.Call (length, [ A.Var list ])) AST.TInt64 state
        in
        (state, (binding, upperUsed)))
      (S.freshValueGenerator func, func.S.freshValueTypes)
      bounds
  in
  let ((lowerId, _) as lower), state =
    bind (A.Prim (A.Gte, A.Var interval.low, int 0L)) AST.TBool state
  in
  let guardId, checks, state =
    List.fold_left
      (fun (previous, checks, state) ((lengthId, _), upperUsed) ->
        let compare = if interval.inclusive || upperUsed then A.Lt else A.Lte in
        let ((upperId, _) as upper), state =
          bind
            (A.Prim (compare, A.Var interval.high, A.Var lengthId))
            AST.TBool state
        in
        let ((guardId, _) as guard), state =
          bind (A.Prim (A.And, A.Var previous, A.Var upperId)) AST.TBool state
        in
        (guardId, guard :: upper :: checks, state))
      (lowerId, [], state) lengths
  in
  versionedEntry func fast slow []
    (List.map fst lengths @ (lower :: List.rev checks))
    guardId state

let version ~scanReads registry resolveFunction checked (func : S.functionDef) =
  let lists =
    List.filter_map
      (fun (param : A.typedParam) ->
        match param.A.typ with
        | AST.TList element -> Some (param.A.id, element)
        | _ -> None)
      func.S.typedParams
  in
  let* firstList, firstElement = List.nth_opt lists 0 in
  let writes = func.S.returnType = AST.TList firstElement in
  if
    S.LabelMap.cardinal func.S.blocks > 16
    || not
         (writes
         || (scanReads && EscapeAnalysisFacts.isScalarType func.S.returnType))
  then None
  else
    let lists = if writes then [ (firstList, firstElement) ] else lists in
    let* interval =
      interval func (fun value -> (not writes) || value = A.Var firstList)
    in
    let params =
      List.map (fun (p : A.typedParam) -> (p.A.id, p.A.typ)) func.S.typedParams
    in
    if
      List.assoc_opt interval.low params <> Some AST.TInt64
      || List.assoc_opt interval.high params <> Some AST.TInt64
    then None
    else
      let known = operations func in
      let preds =
        S.LabelMap.fold
          (fun _ block preds ->
            match block.S.terminator with
            | S.Jump (target, args) ->
                S.LabelMap.update target
                  (fun prior -> Some (args :: Option.value ~default:[] prior))
                  preds
            | _ -> preds)
          func.S.blocks S.LabelMap.empty
      in
      let sources =
        S.LabelMap.fold
          (fun label block sources ->
            match S.LabelMap.find_opt label preds with
            | Some incoming ->
                List.fold_left
                  (fun sources (position, (param : A.typedParam)) ->
                    let from =
                      List.filter_map
                        (fun args -> List.nth_opt args position)
                        incoming
                    in
                    if List.length from = List.length incoming then
                      M.add param.A.id from sources
                    else sources)
                  sources
                  (List.mapi (fun i param -> (i, param)) block.S.parameters)
            | None -> sources)
          func.S.blocks M.empty
      in
      let rec sameLength list visited atom =
        match resolve known atom with
        | A.Var id when id = list -> true
        | A.Var id when writes && not (Values.mem id visited) -> (
            let sameLength = sameLength list (Values.add id visited) in
            match M.find_opt id known with
            | Some (A.IfValue (_, yes, no)) -> sameLength yes && sameLength no
            | Some operation -> (
                match direct operation with
                | Some (target, [ input; _; _ ])
                  when F.tryFind target checked = Some Write ->
                    sameLength input
                | _ -> false)
            | None ->
                Option.exists (List.for_all sameLength) (M.find_opt id sources))
        | _ -> false
      in
      let sameLength list = sameLength list Values.empty in
      let native family parameters result =
        resolveFunction family (AST.TFunction (parameters, result))
      in
      let name suffix = func.S.name ^ suffix in
      let fastName = name "__in_bounds" and slowName = name "__checked" in
      if
        StringOrder.Map.mem fastName registry
        || StringOrder.Map.mem slowName registry
      then None
      else
        let fast = AST.generatedFunctionId fastName
        and slow = AST.generatedFunctionId slowName in
        let unchangedOrStep id op value =
          match resolve known value with
          | A.Var var when var = id -> Some false
          | A.Var var -> (
              match M.find_opt var known with
              | Some (A.Prim (actual, left, A.IntLiteral (A.Int64 1L)))
                when actual = op && resolve known left = A.Var id ->
                  Some true
              | _ -> None)
          | _ -> None
        in
        let backedge result args (block : S.block) =
          match block.S.terminator with
          | S.Return return
            when resolve known return = A.Var result
                 && List.length params = List.length args ->
              let actuals = List.combine (List.map fst params) args in
              let* low = List.assoc_opt interval.low actuals in
              let* high = List.assoc_opt interval.high actuals in
              let* lowerStep = unchangedOrStep interval.low A.Add low in
              let* upperStep = unchangedOrStep interval.high A.Sub high in
              let stable (list, _) =
                Option.exists (sameLength list) (List.assoc_opt list actuals)
              in
              if List.for_all stable lists && (lowerStep || upperStep) then
                Some ()
              else None
          | _ -> None
        in
        let rewrite label (block : S.block)
            (valid, foundLoop, count, accessed, fastBlocks, slowBlocks) =
          let (valid, foundLoop, count, accessed), operations =
            List.fold_left_map
              (fun ((valid, foundLoop, count, accessed) as state)
                   (id, operation) ->
                let both fast slow = (state, ((id, fast), (id, slow))) in
                match direct operation with
                | Some (target, args) when target = func.S.id ->
                    let valid =
                      valid && Option.is_some (backedge id args block)
                    in
                    ( (valid, true, count, accessed),
                      ((id, A.Call (fast, args)), (id, A.Call (slow, args))) )
                | Some (target, input :: index :: rest)
                  when label <> func.S.entry && label <> interval.exit -> (
                    let index = resolve known index in
                    if
                      index <> A.Var interval.low
                      && index <> A.Var interval.high
                    then both operation operation
                    else
                      let replacement =
                        let* access = F.tryFind target checked in
                        let* list, element =
                          List.find_opt
                            (fun (list, _) -> sameLength list input)
                            lists
                        in
                        let listType = AST.TList element in
                        match (access, rest) with
                        | Read, [] ->
                            let* unchecked =
                              native "Darklang.Stdlib.List.__digitsGetAt"
                                [ listType; AST.TInt64 ] element
                            in
                            Some (list, A.Call (unchecked, [ input; index ]))
                        | Write, [ value ] when writes ->
                            let* unchecked =
                              native "Darklang.Stdlib.List.__setAtHelper"
                                [ listType; AST.TInt64; element; AST.TBool ]
                                listType
                            in
                            Some
                              ( list,
                                A.Call
                                  ( unchecked,
                                    [ input; index; value; A.BoolLiteral false ]
                                  ) )
                        | _ -> None
                      in
                      match replacement with
                      | Some (list, replacement) ->
                          let accessed =
                            M.update list
                              (fun previous ->
                                Some
                                  (Option.value ~default:false previous
                                  || index = A.Var interval.high))
                              accessed
                          in
                          ( (valid, foundLoop, count + 1, accessed),
                            ((id, replacement), (id, operation)) )
                      | None -> both operation operation)
                | _ -> both operation operation)
              (valid, foundLoop, count, accessed)
              block.S.operations
          in
          ( valid,
            foundLoop,
            count,
            accessed,
            S.LabelMap.add label
              { block with S.operations = List.map fst operations }
              fastBlocks,
            S.LabelMap.add label
              { block with S.operations = List.map snd operations }
              slowBlocks )
        in
        let valid, foundLoop, count, accessed, fastBlocks, slowBlocks =
          S.LabelMap.fold rewrite func.S.blocks
            (true, false, 0, M.empty, S.LabelMap.empty, S.LabelMap.empty)
        in
        if (not valid) || (not foundLoop) || count < 2 then None
        else
          let used =
            List.filter_map
              (fun (list, element) ->
                Option.map
                  (fun upper -> (list, element, upper))
                  (M.find_opt list accessed))
              lists
          in
          let bounds =
            List.filter_map
              (fun (list, element, upper) ->
                Option.map
                  (fun length -> (list, length, upper))
                  (native "Darklang.Stdlib.List.__length" [ AST.TList element ]
                     AST.TInt64))
              used
          in
          if List.length bounds <> List.length used then None
          else
            Some
              ( wrapper func fast slow interval bounds,
                [
                  {
                    func with
                    S.id = fast;
                    name = fastName;
                    blocks = fastBlocks;
                  };
                  {
                    func with
                    S.id = slow;
                    name = slowName;
                    blocks = slowBlocks;
                  };
                ] )

type payload = Nullable | Boxed

type lookup = {
  list : A.tempId;
  index : A.tempId;
  element : AST.semanticType;
  result : A.tempId;
  tested : A.tempId;
  condition : A.tempId;
  found : S.label;
  payload : payload;
}

let lookupEntry names (func : S.functionDef) =
  let* entry = body func func.S.entry in
  match (entry.S.operations, entry.S.terminator) with
  | ( (result, A.Call (target, [ A.Var list; A.Var index ])) :: checks,
      S.Branch (A.Var branch, yes, no) ) -> (
      let* name = F.tryFind target names in
      let paramType id =
        List.find_map
          (fun (p : A.typedParam) -> if p.A.id = id then Some p.A.typ else None)
          func.S.typedParams
      in
      let* element =
        match (paramType list, paramType index) with
        | Some (AST.TList element), Some AST.TInt64
          when family "Darklang.Stdlib.List.getAt" name
               || family "Builtin.listGetAt" name ->
            Some element
        | _ -> None
      in
      let found comparison eqMeansFound =
        if comparison = A.Eq = eqMeansFound then yes else no
      in
      match checks with
      | [
       ( condition,
         A.Prim
           ( ((A.Eq | A.Neq) as comparison),
             A.Var tested,
             A.IntLiteral (A.Int64 0L) ) );
      ]
        when condition = branch && tested = result
             && LoweringPrimitives.canUseNullaryZeroForPayload element ->
          Some
            {
              list;
              index;
              element;
              result;
              tested;
              condition;
              found = found comparison false;
              payload = Nullable;
            }
      | [
       (tested, A.TupleGet (A.Var option, 0));
       ( condition,
         A.Prim
           ( ((A.Eq | A.Neq) as comparison),
             A.Var operand,
             A.IntLiteral (A.Int64 tag) ) );
      ]
        when option = result && condition = branch && operand = tested
             && (tag = 0L || tag = 1L) ->
          Some
            {
              list;
              index;
              element;
              result;
              tested;
              condition;
              found = found comparison (tag = 0L);
              payload = Boxed;
            }
      | _ -> None)
  | _ -> None

let successors = function
  | S.Return _ -> []
  | S.Jump (label, _) -> [ label ]
  | S.Branch (_, yes, no) -> [ yes; no ]

let edgeDominates (func : S.functionDef) source target goal =
  let rec reachable visited = function
    | [] -> false
    | label :: _ when label = goal -> true
    | label :: pending when List.mem label visited -> reachable visited pending
    | label :: pending ->
        let next =
          match body func label with
          | Some block -> successors block.S.terminator
          | None -> Crash.crash "SSA list bounds: missing block"
        in
        let next =
          if label = source then List.filter (( <> ) target) next else next
        in
        reachable (label :: visited) (next @ pending)
  in
  not (reachable [] [ func.S.entry ])

type step = Forward | Backward

let versionScan registry names (func : S.functionDef) =
  let* lookup = lookupEntry names func in
  let known = operations func in
  let resolve = resolve known in
  let list = A.Var lookup.list and index = A.Var lookup.index in
  let definition atom =
    match resolve atom with A.Var id -> M.find_opt id known | _ -> None
  in
  let lengthCall = function
    | (A.Call (target, [ source ]) | A.BorrowedCall (target, [ source ]))
      when resolve source = list ->
        Option.exists
          (fun name ->
            family "Darklang.Stdlib.List.length" name
            || family "Darklang.Stdlib.List.__length" name)
          (F.tryFind target names)
    | _ -> false
  in
  let rec signedIndex = function
    | A.IntLiteral (A.Int64 _) -> true
    | A.Var id -> (
        match M.find_opt id func.S.freshValueTypes with
        | Some typ -> typ = AST.TInt64
        | None -> (
            match M.find_opt id known with
            | Some (A.Atom value) -> signedIndex value
            | Some (A.TypedAtom (_, typ)) -> typ = AST.TInt64
            | Some (A.Prim ((A.Add | A.Sub), left, right)) ->
                signedIndex left && signedIndex right
            | Some operation -> lengthCall operation
            | None -> false))
    | _ -> false
  in
  let length atom = Option.exists lengthCall (definition atom) in
  let lastIndex atom =
    match definition atom with
    | Some (A.Prim (A.Sub, size, A.IntLiteral (A.Int64 1L))) -> length size
    | _ -> false
  in
  let step atom =
    match definition atom with
    | Some (A.Prim (A.Add, left, right))
      when (resolve left = index && resolve right = int 1L)
           || (resolve right = index && resolve left = int 1L) ->
        Some Forward
    | Some (A.Prim (A.Sub, left, A.IntLiteral (A.Int64 1L)))
      when resolve left = index ->
        Some Backward
    | _ -> None
  in
  (* The incoming index is in bounds. A unit step preserves one endpoint,
     so only the other endpoint needs a guard before the backedge. *)
  let proves direction useYes comparison left right =
    let lower, upper, strict =
      match (comparison, useYes) with
      | A.Lt, true | A.Gte, false -> (left, right, true)
      | A.Lte, true | A.Gt, false -> (left, right, false)
      | A.Gt, true | A.Lte, false -> (right, left, true)
      | A.Gte, true | A.Lt, false -> (right, left, false)
      | _ -> Crash.crash "SSA list bounds: expected ordered comparison"
    in
    match direction with
    | Forward ->
        strict
        && ((step lower = Some Forward && length upper)
           || (resolve lower = index && lastIndex upper))
    | Backward ->
        resolve lower = int 0L
        && (((not strict) && step upper = Some Backward)
           || (strict && resolve upper = index))
  in
  let guarded direction label =
    S.LabelMap.exists
      (fun source block ->
        match block.S.terminator with
        | S.Branch (condition, yes, no) when yes <> no -> (
            match definition condition with
            | Some (A.Prim (((A.Lt | A.Lte | A.Gt | A.Gte) as op), left, right))
              when signedIndex left && signedIndex right ->
                proves direction true op left right
                && edgeDominates func source yes label
                || proves direction false op left right
                   && edgeDominates func source no label
            | _ -> false)
        | _ -> false)
      func.S.blocks
  in
  let params = List.map (fun (p : A.typedParam) -> p.A.id) func.S.typedParams in
  let backedge label result args (block : S.block) =
    match (block.S.terminator, List.rev block.S.operations) with
    | S.Return value, (last, _) :: _
      when last = result
           && resolve value = A.Var result
           && List.length params = List.length args ->
        let actual = List.combine params args in
        let* source = List.assoc_opt lookup.list actual in
        let* next = List.assoc_opt lookup.index actual in
        let* direction = step next in
        if resolve source = list && guarded direction label then Some ()
        else None
    | _ -> None
  in
  let isPayload = function
    | A.TypedAtom (A.Var source, typ) ->
        lookup.payload = Nullable && source = lookup.result
        && typ = lookup.element
    | A.TupleGet (A.Var source, 1) ->
        lookup.payload = Boxed && source = lookup.result
    | _ -> false
  in
  let calls, valid, payloads =
    S.LabelMap.fold
      (fun label block state ->
        List.fold_left
          (fun (calls, valid, payloads) (result, operation) ->
            match direct operation with
            | Some (target, args) when target = func.S.id ->
                ( calls + 1,
                  valid && Option.is_some (backedge label result args block),
                  payloads )
            | _ -> (calls, valid, payloads + Bool.to_int (isPayload operation)))
          state block.S.operations)
      func.S.blocks (0, true, 0)
  in
  let uses = SSAOptimization.useCounts func in
  let used id count = M.find_opt id uses = Some count in
  if
    calls = 0 || (not valid)
    || (not (used lookup.condition 1))
    || (not (used lookup.result (payloads + 1)))
    || (lookup.payload = Boxed && not (used lookup.tested 1))
    || S.LabelMap.exists
         (fun _ block -> List.mem func.S.entry (successors block.S.terminator))
         func.S.blocks
  then None
  else
    let* lengthFn =
      StringOrder.Map.find_opt "Darklang.Stdlib.List.__length_i64" registry
    in
    (* Non-Float slots are machine words. Borrowing the slot keeps the list
       live through the payload's uses and retains it only if it escapes. *)
    let borrow = lookup.element <> AST.TFloat64 in
    let* read =
      StringOrder.Map.find_opt
        (if borrow then "Darklang.Stdlib.List.__digitsGetAt_i64"
         else "Darklang.Stdlib.List.__digitsGetAt_f64")
        registry
    in
    let fastName = func.S.name ^ "__scan_in_bounds" in
    let slowName = func.S.name ^ "__scan_checked" in
    if
      StringOrder.Map.mem fastName registry
      || StringOrder.Map.mem slowName registry
    then None
    else
      let fast = AST.generatedFunctionId fastName
      and slow = AST.generatedFunctionId slowName in
      let state = (S.freshValueGenerator func, func.S.freshValueTypes) in
      let ((size, _) as lengthOp), state =
        bind (A.Call (lengthFn, [ list ])) AST.TInt64 state
      in
      let fastTypes =
        M.add lookup.result lookup.element
          (M.add size AST.TInt64 func.S.freshValueTypes)
      in
      let fastBlocks =
        S.LabelMap.mapi
          (fun label block ->
            if label = func.S.entry then
              let read =
                if borrow then A.BorrowedCall (read, [ list; index ])
                else A.Call (read, [ list; index ])
              in
              {
                block with
                S.operations = [ (lookup.result, read) ];
                terminator = S.Jump (lookup.found, []);
              }
            else
              let operations =
                List.map
                  (fun (id, operation) ->
                    let operation =
                      match direct operation with
                      | Some (target, args) when target = func.S.id ->
                          A.Call (fast, args @ [ A.Var size ])
                      | _ when lengthCall operation -> A.Atom (A.Var size)
                      | _ when lookup.payload = Boxed && isPayload operation ->
                          A.TypedAtom (A.Var lookup.result, lookup.element)
                      | _ -> operation
                    in
                    (id, operation))
                  block.S.operations
              in
              { block with S.operations })
          func.S.blocks
      in
      let slowBlocks =
        S.LabelMap.map
          (fun block ->
            {
              block with
              S.operations =
                List.map
                  (function
                    | id, A.Call (target, args) when target = func.S.id ->
                        (id, A.Call (slow, args))
                    | operation -> operation)
                  block.S.operations;
            })
          func.S.blocks
      in
      let ((low, _) as lower), state =
        bind (A.Prim (A.Gte, index, int 0L)) AST.TBool state
      in
      let ((high, _) as upper), state =
        bind (A.Prim (A.Lt, index, A.Var size)) AST.TBool state
      in
      let ((test, _) as guard), state =
        bind (A.Prim (A.And, A.Var low, A.Var high)) AST.TBool state
      in
      Some
        ( versionedEntry func fast slow [ A.Var size ]
            [ lengthOp; lower; upper; guard ]
            test state,
          [
            {
              func with
              S.id = fast;
              name = fastName;
              blocks = fastBlocks;
              freshValueTypes = fastTypes;
              typedParams =
                func.S.typedParams @ [ { A.id = size; typ = AST.TInt64 } ];
            };
            { func with S.id = slow; name = slowName; blocks = slowBlocks };
          ] )

let split ~scanReads registry functionNames functionRegistry functions =
  let checked =
    List.fold_left
      (fun checked func ->
        match classify functionNames func with
        | Some access -> F.add func.S.id access checked
        | None -> checked)
      F.empty functions
  in
  if F.isEmpty checked && not scanReads then (functions, [])
  else
    let supported =
      lazy
        (F.toList functionRegistry
        |> List.filter (fun (_, (name, _)) ->
            family "Darklang.Stdlib.List.__length" name
            || family "Darklang.Stdlib.List.__digitsGetAt" name
            || family "Darklang.Stdlib.List.__setAtHelper" name))
    in
    let resolveFunction prefix signature =
      List.find_map
        (fun (id, (name, typ)) ->
          if family prefix name && typ = signature then Some id else None)
        (Lazy.force supported)
    in
    let workers, functions =
      List.fold_left_map
        (fun workers func ->
          let result =
            if scanReads && S.LabelMap.cardinal func.S.blocks <= 24 then
              versionScan registry functionNames func
            else None
          in
          let result =
            match result with
            | Some _ -> result
            | None when not (F.isEmpty checked) ->
                version ~scanReads registry resolveFunction checked func
            | None -> None
          in
          match result with
          | Some (wrapper, seen) -> (List.rev_append seen workers, wrapper)
          | None -> (workers, func))
        [] functions
    in
    (functions, List.rev workers)
