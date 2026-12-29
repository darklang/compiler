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

type callback = {
  closure : A.tempId;
  definition : S.functionDef;
  parameters : A.typedParam list;
  operations : (A.typedParam * A.cExpr) list;
  returned : A.atom;
}

let callback definitions closures closure =
  let* target = M.find_opt closure closures in
  let* (definition : S.functionDef) =
    FunctionIdMap.tryFind target definitions
  in
  match definition.S.typedParams with
  | env :: parameters
    when env.A.typ = AST.TTuple [ AST.TInt64 ]
         && List.for_all (fun param -> param.A.typ = AST.TInt64) parameters
         && definition.S.returnType = AST.TInt64
         && S.LabelMap.cardinal definition.S.blocks = 1 -> (
      let* block = S.LabelMap.find_opt definition.S.entry definition.S.blocks in
      let types = definition.S.freshValueTypes in
      match block.S.terminator with
      | S.Return returned
        when scalarAtom types returned && block.S.parameters = []
             && List.length block.S.operations <= 16 ->
          let rec check reversed = function
            | [] -> Some (List.rev reversed)
            | (id, operation) :: rest ->
                let* typ = M.find_opt id types in
                if scalarType typ && totalScalar types operation then
                  check (({ A.id; typ }, operation) :: reversed) rest
                else None
          in
          let* operations = check [] block.S.operations in
          Some { closure; definition; parameters; operations; returned }
      | _ -> None)
  | _ -> None

let compose id name map (mapInput : A.typedParam) fold (element : A.typedParam)
    =
  let definition = fold.definition in
  let (types, _, substitutions), mappedOperations =
    List.fold_left_map
      (fun (types, gen, substitutions) ((param : A.typedParam), operation) ->
        let id, gen = A.freshVar gen in
        let mapped = ANFSubstitution.substCExpr substitutions operation in
        ( ( M.add id param.A.typ types,
            gen,
            M.add param.A.id (A.Var id) substitutions ),
          (id, mapped) ))
      ( definition.S.freshValueTypes,
        S.freshValueGenerator definition,
        M.singleton mapInput.A.id (A.Var element.A.id) )
      map.operations
  in
  let mapped = ANFSubstitution.substAtom substitutions map.returned in
  let substitute = M.singleton element.A.id mapped in
  let foldedOperations =
    List.map
      (fun ((param : A.typedParam), operation) ->
        (param.A.id, ANFSubstitution.substCExpr substitute operation))
      fold.operations
  in
  let entry = definition.S.entry in
  let block : S.block =
    {
      S.label = entry;
      parameters = [];
      operations = mappedOperations @ foldedOperations;
      terminator = S.Return (ANFSubstitution.substAtom substitute fold.returned);
    }
  in
  {
    definition with
    S.id;
    name;
    blocks = S.LabelMap.singleton entry block;
    freshValueTypes = types;
  }

type mapSite = { result : A.tempId; input : A.atom; callback : callback }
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

let rewriteBlock functionIds mapId foldId definitions counts types workers
    (block : S.block) =
  let singleUse id = M.find_opt id (Lazy.force counts) = Some 1 in
  let rec scan closures pending edits workers = function
    | [] -> (edits, workers)
    | (id, operation) :: rest -> (
        match operation with
        | A.ClosureAlloc (target, []) ->
            scan (M.add id target closures) pending edits workers rest
        | A.Call (target, [ input; A.Var closure ]) when target = mapId ->
            let pending =
              if singleUse id && singleUse closure then
                let* found = callback definitions closures closure in
                Some { result = id; input; callback = found }
              else None
            in
            scan closures pending edits workers rest
        | A.Call (target, [ A.Var mapped; initial; A.Var closure ])
          when target = foldId -> (
            let fusion =
              let* map = pending in
              if map.result <> mapped || not (singleUse closure) then None
              else
                let* fold = callback definitions closures closure in
                match (map.callback.parameters, fold.parameters) with
                | [ mapInput ], [ _; element ] ->
                    let* worker, workers =
                      workerFor functionIds workers map.callback mapInput fold
                        element
                    in
                    Some (map, worker, workers)
                | _ -> None
            in
            match fusion with
            | Some (map, worker, workers) ->
                let edits =
                  edits |> M.add map.result None
                  |> M.add map.callback.closure None
                  |> M.add closure (Some (A.ClosureAlloc (worker.S.id, [])))
                  |> M.add id
                       (Some
                          (A.Call (target, [ map.input; initial; A.Var closure ])))
                in
                scan closures None edits workers rest
            | None -> scan closures None edits workers rest)
        | _ ->
            let pending =
              if totalScalar types operation then pending else None
            in
            scan closures pending edits workers rest)
  in
  let edits, workers = scan M.empty None M.empty workers block.S.operations in
  if M.is_empty edits then (block, types, workers)
  else
    let operations =
      List.filter_map
        (fun (id, operation) ->
          match M.find_opt id edits with
          | Some replacement ->
              Option.map (fun replacement -> (id, replacement)) replacement
          | None -> Some (id, operation))
        block.S.operations
    in
    let types =
      M.fold
        (fun id replacement types ->
          match replacement with None -> M.remove id types | Some _ -> types)
        edits types
    in
    ({ block with S.operations }, types, workers)

let fuse functionIds functions =
  let resolve name = StringOrder.Map.find_opt name functionIds in
  match
    ( resolve "Darklang.Stdlib.List.map_i64_i64",
      resolve "Darklang.Stdlib.List.fold_i64_i64" )
  with
  | Some mapId, Some foldId ->
      let hasMap (func : S.functionDef) =
        S.LabelMap.exists
          (fun _ block ->
            List.exists
              (function _, A.Call (target, _) -> target = mapId | _ -> false)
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
                      rewriteBlock functionIds mapId foldId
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
