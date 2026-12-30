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

let interval func list =
  let* entry = body func func.S.entry in
  match (entry.S.operations, entry.S.terminator) with
  | ( [ (condition, A.Prim (op, A.Var left, A.Var right)) ],
      S.Branch (A.Var branch, yes, no) )
    when branch = condition && left <> right ->
      let returnsList label =
        match body func label with
        | Some
            {
              S.operations = [];
              parameters = [];
              terminator = S.Return (A.Var value);
              _;
            } ->
            value = list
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
      if returnsList no then
        Option.map
          (fun (low, high, inclusive) -> { low; high; inclusive; exit = no })
          (order op)
      else if returnsList yes then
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

let wrapper func fast slow interval length list upperUsed =
  let bind expression typ (gen, types) =
    let id, gen = A.freshVar gen in
    ((id, expression), (gen, M.add id typ types))
  in
  let args =
    List.map (fun (param : A.typedParam) -> A.Var param.A.id) func.S.typedParams
  in
  let makeCall target state =
    bind (A.Call (target, args)) func.S.returnType state
  in
  let ((lengthId, _) as length), state =
    bind
      (A.Call (length, [ A.Var list ]))
      AST.TInt64
      (S.freshValueGenerator func, func.S.freshValueTypes)
  in
  let ((lowerId, _) as lower), state =
    bind (A.Prim (A.Gte, A.Var interval.low, int 0L)) AST.TBool state
  in
  let compare = if interval.inclusive || upperUsed then A.Lt else A.Lte in
  let ((upperId, _) as upper), state =
    bind (A.Prim (compare, A.Var interval.high, A.Var lengthId)) AST.TBool state
  in
  let ((guardId, _) as guard), state =
    bind (A.Prim (A.And, A.Var lowerId, A.Var upperId)) AST.TBool state
  in
  let ((fastResult, _) as fastCall), state = makeCall fast state in
  let ((slowResult, _) as slowCall), (_, freshValueTypes) =
    makeCall slow state
  in
  let entry = S.Label 0 and fastLabel = S.Label 1 and slowLabel = S.Label 2 in
  let arm label call result : S.block =
    {
      S.label;
      parameters = [];
      operations = [ call ];
      terminator = S.Return (A.Var result);
    }
  in
  let blocks =
    S.LabelMap.of_list
      [
        ( entry,
          {
            S.label = entry;
            parameters = [];
            operations = [ length; lower; upper; guard ];
            terminator = S.Branch (A.Var guardId, fastLabel, slowLabel);
          } );
        (fastLabel, arm fastLabel fastCall fastResult);
        (slowLabel, arm slowLabel slowCall slowResult);
      ]
  in
  { func with S.entry; blocks; freshValueTypes }

let version registry resolveFunction checked (func : S.functionDef) =
  let* list, element =
    List.find_map
      (fun (param : A.typedParam) ->
        match param.A.typ with
        | AST.TList element -> Some (param.A.id, element)
        | _ -> None)
      func.S.typedParams
  in
  let listType = AST.TList element in
  if func.S.returnType <> listType || S.LabelMap.cardinal func.S.blocks > 16
  then None
  else
    let* interval = interval func list in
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
      let rec sameLength visited atom =
        match resolve known atom with
        | A.Var id when id = list -> true
        | A.Var id when not (Values.mem id visited) -> (
            let sameLength = sameLength (Values.add id visited) in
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
      let sameLength = sameLength Values.empty in
      let native family parameters result =
        resolveFunction family (AST.TFunction (parameters, result))
      in
      let* length =
        native "Darklang.Stdlib.List.__length" [ listType ] AST.TInt64
      in
      let read =
        native "Darklang.Stdlib.List.__digitsGetAt" [ listType; AST.TInt64 ]
          element
      in
      let write =
        native "Darklang.Stdlib.List.__setAtHelper"
          [ listType; AST.TInt64; element; AST.TBool ]
          listType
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
              let* list = List.assoc_opt list actuals in
              if sameLength list && (lowerStep || upperStep) then Some ()
              else None
          | _ -> None
        in
        let rewrite label (block : S.block)
            (valid, foundLoop, count, upperUsed, fastBlocks, slowBlocks) =
          let (valid, foundLoop, count, upperUsed), operations =
            List.fold_left_map
              (fun ((valid, foundLoop, count, upperUsed) as state)
                   (id, operation) ->
                let both fast slow = (state, ((id, fast), (id, slow))) in
                match direct operation with
                | Some (target, args) when target = func.S.id ->
                    let valid =
                      valid && Option.is_some (backedge id args block)
                    in
                    ( (valid, true, count, upperUsed),
                      ((id, A.Call (fast, args)), (id, A.Call (slow, args))) )
                | Some (target, input :: index :: rest)
                  when label <> func.S.entry && label <> interval.exit
                       && sameLength input -> (
                    let index = resolve known index in
                    if
                      index <> A.Var interval.low
                      && index <> A.Var interval.high
                    then both operation operation
                    else
                      let replacement =
                        match (F.tryFind target checked, rest) with
                        | Some Read, [] ->
                            Option.map
                              (fun unchecked ->
                                A.Call (unchecked, [ input; index ]))
                              read
                        | Some Write, [ value ] ->
                            Option.map
                              (fun unchecked ->
                                A.Call
                                  ( unchecked,
                                    [ input; index; value; A.BoolLiteral false ]
                                  ))
                              write
                        | _ -> None
                      in
                      match replacement with
                      | Some replacement ->
                          ( ( valid,
                              foundLoop,
                              count + 1,
                              upperUsed || index = A.Var interval.high ),
                            ((id, replacement), (id, operation)) )
                      | None -> both operation operation)
                | _ -> both operation operation)
              (valid, foundLoop, count, upperUsed)
              block.S.operations
          in
          ( valid,
            foundLoop,
            count,
            upperUsed,
            S.LabelMap.add label
              { block with S.operations = List.map fst operations }
              fastBlocks,
            S.LabelMap.add label
              { block with S.operations = List.map snd operations }
              slowBlocks )
        in
        let valid, foundLoop, count, upperUsed, fastBlocks, slowBlocks =
          S.LabelMap.fold rewrite func.S.blocks
            (true, false, 0, false, S.LabelMap.empty, S.LabelMap.empty)
        in
        if (not valid) || (not foundLoop) || count < 2 then None
        else
          Some
            ( wrapper func fast slow interval length list upperUsed,
              [
                { func with S.id = fast; name = fastName; blocks = fastBlocks };
                { func with S.id = slow; name = slowName; blocks = slowBlocks };
              ] )

let split registry functionNames functionRegistry functions =
  let checked =
    List.fold_left
      (fun checked func ->
        match classify functionNames func with
        | Some access -> F.add func.S.id access checked
        | None -> checked)
      F.empty functions
  in
  if F.isEmpty checked then (functions, [])
  else
    let supported =
      F.toList functionRegistry
      |> List.filter (fun (_, (name, _)) ->
          family "Darklang.Stdlib.List.__length" name
          || family "Darklang.Stdlib.List.__digitsGetAt" name
          || family "Darklang.Stdlib.List.__setAtHelper" name)
    in
    let resolveFunction prefix signature =
      List.find_map
        (fun (id, (name, typ)) ->
          if family prefix name && typ = signature then Some id else None)
        supported
    in
    let workers, functions =
      List.fold_left_map
        (fun workers func ->
          match version registry resolveFunction checked func with
          | Some (wrapper, seen) -> (List.rev_append seen workers, wrapper)
          | None -> (workers, func))
        [] functions
    in
    (functions, List.rev workers)
