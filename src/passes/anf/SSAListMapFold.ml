(* SSAListMapFold.ml - Compose total scalar callbacks before list traversal is inlined. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = ANFConstants.TempMap

let ( let* ) = Option.bind
let scalarType = function AST.TInt64 | AST.TBool -> true | _ -> false

let scalarAtom types = function
  | A.IntLiteral (A.Int64 _) | A.BoolLiteral _ -> true
  | A.Var id -> Option.exists scalarType (M.find_opt id types)
  | _ -> false

(* A DCE-safe operation can still read memory or fail. Only admit operations
   over immediate values that can run between two iterations in either phase. *)
let totalScalar types = function
  | A.Atom value | A.UnaryPrim (_, value) -> scalarAtom types value
  | A.TypedAtom (value, typ) -> scalarType typ && scalarAtom types value
  | A.Prim ((A.Div | A.Mod), _, _) -> false
  | A.Prim (_, left, right) -> scalarAtom types left && scalarAtom types right
  | A.IfValue (condition, yes, no) ->
      scalarAtom types condition && scalarAtom types yes && scalarAtom types no
  | _ -> false

(* Inline one level of straight-line scalar code into the callback proof.
   Calls have atom arguments, so substitution cannot duplicate evaluation.
   Apply the size limit to the expanded body, including every helper. *)
let expandHelper definitions types state target args =
  let* (helper : S.functionDef) = FunctionIdMap.tryFind target definitions in
  let* block = S.LabelMap.find_opt helper.S.entry helper.S.blocks in
  let params = helper.S.typedParams in
  match block.S.terminator with
  | S.Return returned
    when block.S.parameters = []
         && S.LabelMap.cardinal helper.S.blocks = 1
         && List.length params = List.length args
         && List.for_all (fun p -> scalarType p.A.typ) params
         && List.for_all (scalarAtom types) args
         && List.length block.S.operations <= 16 ->
      let subst =
        List.fold_left2 (fun m p x -> M.add p.A.id x m) M.empty params args
      in
      let rec copy subst state acc = function
        | [] ->
            Some (List.rev acc, ANFSubstitution.substAtom subst returned, state)
        | (id, op) :: rest ->
            let* typ = M.find_opt id helper.S.freshValueTypes in
            if scalarType typ && totalScalar helper.S.freshValueTypes op then
              let op = ANFSubstitution.substCExpr subst op in
              let ((fresh, _) as binding), state =
                SSAListBounds.bind op typ state
              in
              copy (M.add id (A.Var fresh) subst) state (binding :: acc) rest
            else None
      in
      copy subst state [] block.S.operations
  | _ -> None

(* Int64 add and multiply wrap. Keep literals on the right and cancel
   inverse operations even when the repeated operand is a captured value. *)
let normalize definitions = function
  | A.Prim (((A.Add | A.Mul) as op), (A.IntLiteral _ as k), (A.Var _ as x)) ->
      A.Prim (op, x, k)
  | A.Prim (A.Sub, A.Var sum, y) as op -> (
      match M.find_opt sum definitions with
      | Some (A.Prim (A.Add, a, b)) when b = y -> A.Atom a
      | Some (A.Prim (A.Add, a, b)) when a = y -> A.Atom b
      | _ -> op)
  | op -> op

type callback = {
  closure : A.tempId;
  env : A.typedParam;
  captures : A.atom list;
  captureTypes : AST.semanticType list;
  definition : S.functionDef;
  parameters : A.typedParam list;
  operations : (A.typedParam * A.cExpr) list;
  returned : A.atom;
}

(* Once totality is proved, dead arithmetic and projections can be dropped.
   If no projection survives, omit the entire capture payload at the call site.
   Otherwise preserve the original offsets, even for partially used tuples. *)
let trimEnvironment env captures captureTypes operations returned =
  if captures = [] then (operations, captures, captureTypes)
  else
    let module T = ANFEffects.TempSet in
    let live, operations =
      List.fold_right
        (fun ((param, op) as binding) ((live, kept) as state) ->
          if T.mem param.A.id live then
            (ANFEffects.addCExprUses op live, binding :: kept)
          else state)
        operations
        (ANFEffects.addAtomUse returned T.empty, [])
    in
    if T.mem env.A.id live then (operations, captures, captureTypes)
    else (operations, [], [])

let callback definitions closures closure resultType =
  let* target, captures = M.find_opt closure closures in
  let* (definition : S.functionDef) =
    FunctionIdMap.tryFind target definitions
  in
  match definition.S.typedParams with
  | ({ A.typ = AST.TTuple (AST.TInt64 :: captureTypes); _ } as env)
    :: parameters
    when List.length captureTypes = List.length captures
         && List.for_all scalarType captureTypes
         && List.for_all (fun param -> param.A.typ = AST.TInt64) parameters
         && definition.S.returnType = resultType
         && S.LabelMap.cardinal definition.S.blocks = 1 -> (
      let* block = S.LabelMap.find_opt definition.S.entry definition.S.blocks in
      let types = definition.S.freshValueTypes in
      match block.S.terminator with
      | S.Return returned
        when scalarAtom types returned && block.S.parameters = []
             && List.length block.S.operations <= 16 ->
          let rec check ((_, types) as state) known remaining reversed =
            function
            | [] -> Some (List.rev reversed, types)
            | _ when remaining = 0 -> None
            | ( id,
                ( A.Call (target, args)
                | A.BorrowedCall (target, args)
                | A.TailCall (target, args) ) )
              :: rest ->
                let* ops, result, state =
                  expandHelper definitions types state target args
                in
                check state known remaining reversed
                  (ops @ ((id, A.Atom result) :: rest))
            | (id, operation) :: rest ->
                let* typ = M.find_opt id types in
                let operation = normalize known operation in
                let safe =
                  match operation with
                  | A.TupleGet (A.Var id, index) when id = env.A.id ->
                      index >= 1 && index <= List.length captures
                  | _ -> totalScalar types operation
                in
                if scalarType typ && safe then
                  check state (M.add id operation known) (remaining - 1)
                    (({ A.id; typ }, operation) :: reversed)
                    rest
                else None
          in
          let* operations, freshValueTypes =
            check
              (S.freshValueGenerator definition, types)
              M.empty 16 []
              (List.map
                 (fun (id, op) ->
                   (id, SSATraversal.expandPrimitive definitions op))
                 block.S.operations)
          in
          let operations, captures, captureTypes =
            trimEnvironment env captures captureTypes operations returned
          in
          let definition = { definition with S.freshValueTypes } in
          Some
            {
              closure;
              env;
              captures;
              captureTypes;
              definition;
              parameters;
              operations;
              returned;
            }
      | _ -> None)
  | _ -> None

let compose id name map (mapInput : A.typedParam) fold (element : A.typedParam)
    =
  let definition = fold.definition in
  (* Fold projections retain their offsets. Mapper captures follow them in
     the combined environment and remain ordinary arguments at every site. *)
  let env =
    {
      fold.env with
      A.typ = AST.TTuple (AST.TInt64 :: (fold.captureTypes @ map.captureTypes));
    }
  in
  let (types, gen, substitutions), mappedOperations =
    List.fold_left_map
      (fun (types, gen, substitutions) ((param : A.typedParam), operation) ->
        let id, gen = A.freshVar gen in
        let mapped =
          match operation with
          | A.TupleGet (A.Var source, index) when source = map.env.A.id ->
              A.TupleGet (A.Var env.A.id, index + List.length fold.captures)
          | _ -> ANFSubstitution.substCExpr substitutions operation
        in
        ( ( M.add id param.A.typ types,
            gen,
            M.add param.A.id (A.Var id) substitutions ),
          (id, mapped) ))
      ( M.add env.A.id env.A.typ definition.S.freshValueTypes,
        S.freshValueGenerator definition,
        M.singleton mapInput.A.id (A.Var element.A.id) )
      map.operations
  in
  let mapped = ANFSubstitution.substAtom substitutions map.returned in
  let filtering = map.definition.S.returnType = AST.TBool in
  let substitute =
    if filtering then M.empty else M.singleton element.A.id mapped
  in
  let foldedOperations =
    List.map
      (fun ((param : A.typedParam), operation) ->
        (param.A.id, ANFSubstitution.substCExpr substitute operation))
      fold.operations
  in
  let returned = ANFSubstitution.substAtom substitute fold.returned in
  let types, final, returned =
    match (filtering, fold.parameters) with
    | true, acc :: _ ->
        (* Both callbacks are total, so evaluating the rejected item's scalar
           result and selecting the old accumulator is unobservable. *)
        let id, _ = A.freshVar gen in
        ( M.add id acc.A.typ types,
          [ (id, A.IfValue (mapped, returned, A.Var acc.A.id)) ],
          A.Var id )
    | _ -> (types, [], returned)
  in
  let entry = definition.S.entry in
  let block : S.block =
    {
      S.label = entry;
      parameters = [];
      operations = mappedOperations @ foldedOperations @ final;
      terminator = S.Return returned;
    }
  in
  {
    definition with
    S.id;
    name;
    typedParams = env :: fold.parameters;
    blocks = S.LabelMap.singleton entry block;
    freshValueTypes = types;
  }

type mapSite = {
  earlierClosures : (AST.functionId * A.atom list) M.t;
  removed : A.tempId list;
  result : A.tempId;
  input : A.atom;
  callback : callback;
}

type workers = { budget : int; definitions : S.functionDef FunctionIdMap.t }

let workerFor functionIds workers map mapInput fold element =
  let name =
    Printf.sprintf "%s__map_fold_%s" fold.definition.S.name
      (AST.functionIdString map.definition.S.id)
  in
  let id = AST.generatedFunctionId name in
  match FunctionIdMap.tryFind id workers.definitions with
  | Some worker when worker.S.name = name -> Some (worker, workers)
  | Some _ -> Crash.crash ("Conflicting list map/fold worker identity: " ^ name)
  | None when workers.budget = 0 || StringOrder.Map.mem name functionIds -> None
  | None ->
      let worker = compose id name map mapInput fold element in
      Some
        ( worker,
          {
            budget = workers.budget - 1;
            definitions = FunctionIdMap.add id worker workers.definitions;
          } )

let rewriteBlock functionIds producers foldId definitions counts types workers
    (block : S.block) =
  let singleUse id = M.find_opt id (Lazy.force counts) = Some 1 in
  let rec scan closures pending edits workers = function
    | [] -> (edits, workers)
    | (id, operation) :: rest -> (
        match operation with
        | A.ClosureAlloc (target, captures) ->
            scan
              (M.add id (target, captures) closures)
              pending edits workers rest
        | A.Call (target, [ input; A.Var closure ])
          when List.mem_assoc target producers ->
            let pending =
              if singleUse id && singleUse closure then
                let* resultType = List.assoc_opt target producers in
                let* found = callback definitions closures closure resultType in
                Some
                  {
                    earlierClosures = closures;
                    removed = [ id ];
                    result = id;
                    input;
                    callback = found;
                  }
              else None
            in
            scan closures pending edits workers rest
        | A.Call (target, [ A.Var mapped; initial; A.Var closure ])
          when target = foldId -> (
            let fusion =
              let* map = pending in
              if
                map.result <> mapped
                || (not (singleUse closure))
                || map.callback.captures <> []
                   && M.mem closure map.earlierClosures
              then None
              else
                let* fold = callback definitions closures closure AST.TInt64 in
                match (map.callback.parameters, fold.parameters) with
                | [ mapInput ], [ _; element ] ->
                    let* worker, workers =
                      workerFor functionIds workers map.callback mapInput fold
                        element
                    in
                    Some
                      ( map,
                        worker,
                        fold.captures @ map.callback.captures,
                        workers )
                | _ -> None
            in
            match fusion with
            | Some (map, worker, captures, workers) ->
                (* Rebuild at the fold closure site. Mapper captures are
                   available here only if this closure follows the producer. *)
                let edits =
                  List.fold_left
                    (fun edits id -> M.add id [] edits)
                    edits
                    (map.callback.closure :: map.removed)
                  |> M.add closure
                       [ (closure, A.ClosureAlloc (worker.S.id, captures)) ]
                  |> M.add id
                       [
                         ( id,
                           A.Call (target, [ map.input; initial; A.Var closure ])
                         );
                       ]
                in
                scan closures None edits workers rest
            | None -> scan closures None edits workers rest)
        | A.Atom (A.Var alias) | A.TypedAtom (A.Var alias, _) ->
            let pending =
              match pending with
              | Some map when map.result = alias && singleUse id ->
                  Some { map with result = id; removed = id :: map.removed }
              | _ -> pending
            in
            scan closures pending edits workers rest
        | _ ->
            let pending =
              if totalScalar types operation then pending else None
            in
            scan closures pending edits workers rest)
  in
  let edits, workers = scan M.empty None M.empty workers block.S.operations in
  ( SSATraversal.rewriteBlock edits block,
    SSATraversal.rewriteTypes edits types,
    workers )

let fuse functionIds functions =
  let resolve name = StringOrder.Map.find_opt name functionIds in
  let producers =
    List.filter_map
      (fun (name, typ) ->
        Option.map
          (fun id -> (id, typ))
          (resolve ("Darklang.Stdlib.List." ^ name)))
      [
        ("map_i64_i64", AST.TInt64);
        ("filter_i64", AST.TBool);
        ("__filter_i64", AST.TBool);
      ]
  in
  match resolve "Darklang.Stdlib.List.fold_i64_i64" with
  | Some foldId when producers <> [] ->
      let hasMap (func : S.functionDef) =
        S.LabelMap.exists
          (fun _ block ->
            List.exists
              (function
                | _, A.Call (target, _) -> List.mem_assoc target producers
                | _ -> false)
              block.S.operations)
          func.S.blocks
      in
      let definitions =
        lazy
          (FunctionIdMap.ofList
             (List.map
                (fun (func : S.functionDef) -> (func.S.id, func))
                functions))
      in
      let workers, functions =
        List.fold_left_map
          (fun workers func ->
            if not (hasMap func) then (workers, func)
            else
              let counts = lazy (SSAOptimization.useCounts func) in
              let blocks, types, workers =
                S.LabelMap.fold
                  (fun label block (blocks, types, workers) ->
                    let block, types, workers =
                      rewriteBlock functionIds producers foldId
                        (Lazy.force definitions) counts types workers block
                    in
                    (S.LabelMap.add label block blocks, types, workers))
                  func.S.blocks
                  (func.S.blocks, func.S.freshValueTypes, workers)
              in
              (workers, { func with S.blocks; freshValueTypes = types }))
          { budget = 16; definitions = FunctionIdMap.empty }
          functions
      in
      (functions, List.of_seq (FunctionIdMap.values workers.definitions))
  | _ -> (functions, [])
