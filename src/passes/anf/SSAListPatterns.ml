(* SSAListPatterns.ml - Lower nonempty list projections without a call on skew digits. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module M = RcTypeFacts.TempMap
module Set = ANFEffects.TempSet
module F = DirectCallFacts

let named reg target name =
  match FunctionIdMap.tryFind target reg with
  | Some (actual, _) -> String.equal actual name
  | None -> false

let borrowedHead reg = function
  | A.BorrowedCall (target, [ A.Var source ])
    when named reg target "Darklang.Stdlib.List.__headUnsafe_i64" ->
      Some source
  | _ -> None

(* The dedicated JSON tuple accessor returns an owned value. Leave that
   path intact. Float heads need the floating-point load and calling convention. *)
type payload = Word | Float

let head reg = function
  | A.Call (target, [ A.Var source ])
    when named reg target "Darklang.Stdlib.List.__headUnsafeFloat" ->
      Some (source, Float)
  | op -> Option.map (fun source -> (source, Word)) (borrowedHead reg op)

let word n = A.IntLiteral (A.Int64 n)

let definitions (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block defs ->
      List.fold_left
        (fun defs (id, op) -> M.add id op defs)
        defs block.S.operations)
    func.S.blocks M.empty

(* An entire skew spine stays skew when peeled. A digit alone is insufficient:
   pushing onto a vector makes a digit whose rest can still be a vector.
   LoweringAggregates tags literal digits with BitOr on a fresh raw block.
   Library constructors use RawPtrToList and may have mixed tails. *)
let rec skew reg defs params = function
  | A.IntLiteral (A.Int64 0L) -> true
  | A.Var id -> (
      match M.find_opt id defs with
      | None -> Set.mem id params
      | Some (A.Atom value | A.TypedAtom (value, _)) ->
          skew reg defs params value
      | Some (A.Prim (A.BitOr, A.Var ptr, A.IntLiteral (A.Int64 1L))) ->
          M.find_opt ptr defs = Some (A.RawAlloc (word 40L))
      | Some (A.Call (target, [ value ]))
        when named reg target "Darklang.Stdlib.List.__tail_i64" ->
          skew reg defs params value
      | _ -> false)
  | _ -> false

let parameters known id =
  Option.value ~default:Set.empty (FunctionIdMap.tryFind id known)

(* Start optimistically for closed, directly called functions. Remove a
   parameter as soon as any caller can pass a vector, including through a
   recursive call. In particular walk (tail xs) preserves a proven spine. *)
let skewParameters reg compiledApart functions =
  let analysis = SSADirectCallSpecialization.analyzeProgram functions in
  let candidates =
    List.fold_left
      (fun acc (func : S.functionDef) ->
        if
          compiledApart func.S.id
          || F.FunctionSet.mem func.S.id analysis.F.indirectTargets
          || not (FunctionIdMap.containsKey func.S.id analysis.F.directCalls)
        then acc
        else
          let params =
            List.filter_map
              (fun (p : A.typedParam) ->
                match p.A.typ with AST.TList _ -> Some p.A.id | _ -> None)
              func.S.typedParams
          in
          if params = [] then acc
          else FunctionIdMap.add func.S.id (Set.of_list params) acc)
      FunctionIdMap.empty functions
  in
  let targets =
    FunctionIdMap.ofList
      (List.map
         (fun (func : S.functionDef) -> (func.S.id, func.S.typedParams))
         functions)
  in
  let calls =
    List.concat_map
      (fun (caller : S.functionDef) ->
        let defs = definitions caller in
        S.LabelMap.bindings caller.S.blocks
        |> List.concat_map (fun (_, block) ->
            List.filter_map
              (function
                | ( _,
                    ( A.Call (target, args)
                    | A.BorrowedCall (target, args)
                    | A.TailCall (target, args) ) )
                  when FunctionIdMap.containsKey target candidates ->
                    Some (caller.S.id, defs, target, args)
                | _ -> None)
              block.S.operations))
      functions
  in
  let refine known (caller, defs, target, args) =
    let params = parameters known target in
    if Set.is_empty params then known
    else
      let params =
        match FunctionIdMap.tryFind target targets with
        | Some formals when List.length formals = List.length args ->
            List.fold_left2
              (fun keep (param : A.typedParam) arg ->
                if
                  Set.mem param.A.id keep
                  && not (skew reg defs (parameters known caller) arg)
                then Set.remove param.A.id keep
                else keep)
              params formals args
        | _ -> Set.empty
      in
      FunctionIdMap.add target params known
  in
  let rec settle known =
    let next = List.fold_left refine known calls in
    if
      FunctionIdMap.forall
        (fun id params -> Set.equal params (parameters next id))
        known
    then known
    else settle next
  in
  settle candidates

type builder = {
  blocks : S.block S.LabelMap.t;
  types : AST.semanticType M.t;
  gen : A.varGen;
  label : int;
}

let fresh typ state =
  let id, gen = A.freshVar state.gen in
  (id, { state with types = M.add id typ state.types; gen })

let emit block state =
  { state with blocks = S.LabelMap.add block.S.label block state.blocks }

(* Both kinds of skew tree keep the first value at byte zero. The caller has
   already checked for the empty list. *)
let loadHead payload source result state =
  let hint = match payload with Word -> None | Float -> Some AST.TFloat64 in
  let digit, state = fresh AST.TInternalRawPtr state in
  let tree, state = fresh AST.TInt64 state in
  let node, state = fresh AST.TInternalRawPtr state in
  ( [
      (digit, A.ListToRawPtr (A.Var source));
      (tree, A.RawGet (A.Var digit, word 16L, None));
      (node, A.ListToRawPtr (A.Var tree));
      (result, A.RawGet (A.Var node, word 0L, hint));
    ],
    state )

let lower reg ids known (func : S.functionDef) =
  let defs = definitions func in
  let params = parameters known func.S.id in
  let rec walk state block rev = function
    | [] -> emit { block with S.operations = List.rev rev } state
    | ((id, op) as binding) :: rest -> (
        match head reg op with
        | None -> walk state block (binding :: rev) rest
        | Some (source, payload) when skew reg defs params (A.Var source) ->
            let loads, state = loadHead payload source id state in
            walk state block (List.rev_append loads rev) rest
        | Some (source, payload) ->
            (* Splitting after RC preserves the borrow across the join. A
               vector's start offset may be nonzero even for a singleton. *)
            let repr =
              match payload with Word -> AST.TInt64 | Float -> AST.TFloat64
            in
            let tag, state = fresh AST.TInt64 state in
            let vector, state = fresh AST.TBool state in
            let skewValue, state = fresh repr state in
            let vectorValue, state = fresh repr state in
            let loads, state = loadHead payload source skewValue state in
            let skew = S.Label state.label in
            let slow = S.Label (state.label + 1) in
            let join = S.Label (state.label + 2) in
            let state = { state with label = state.label + 3 } in
            let check =
              [
                (tag, A.Prim (A.BitAnd, A.Var source, word 7L));
                (vector, A.Prim (A.Eq, A.Var tag, word 4L));
              ]
            in
            let path label operations value =
              {
                S.label;
                parameters = [];
                operations;
                terminator = S.Jump (join, [ A.Var value ]);
              }
            in
            let readVector =
              let name =
                match payload with
                | Word -> "Darklang.Stdlib.List.__vectorGet_i64"
                | Float -> "Darklang.Stdlib.List.__vectorGet_f64"
              in
              match StringOrder.Map.find_opt name ids with
              | Some target -> A.Call (target, [ A.Var source; word 0L ])
              | None -> op
            in
            let state =
              state
              |> emit
                   {
                     block with
                     S.operations = List.rev_append rev check;
                     terminator = S.Branch (A.Var vector, slow, skew);
                   }
              |> emit (path skew loads skewValue)
              |> emit (path slow [ (vectorValue, readVector) ] vectorValue)
            in
            let typ =
              match M.find_opt id state.types with
              | Some typ -> typ
              | None -> Crash.crash "SSA list head has no result type"
            in
            walk state
              {
                S.label = join;
                parameters = [ { A.id; typ } ];
                operations = [];
                terminator = block.S.terminator;
              }
              [] rest)
  in
  let next =
    M.fold (fun (A.TempId i) _ n -> max i n) func.S.freshValueTypes 4000 + 1
  in
  let label =
    S.LabelMap.fold (fun (S.Label i) _ n -> max i n) func.S.blocks 0 + 1
  in
  let state =
    S.LabelMap.fold
      (fun _ block state -> walk state block [] block.S.operations)
      func.S.blocks
      {
        blocks = S.LabelMap.empty;
        types = func.S.freshValueTypes;
        gen = A.VarGen next;
        label;
      }
  in
  { func with S.blocks = state.blocks; freshValueTypes = state.types }

let optimize ~compiledApart ids reg functions =
  let hasHead (func : S.functionDef) =
    S.LabelMap.exists
      (fun _ block ->
        List.exists
          (fun (_, op) -> Option.is_some (head reg op))
          block.S.operations)
      func.S.blocks
  in
  if not (List.exists hasHead functions) then functions
  else
    let known = skewParameters reg compiledApart functions in
    List.map
      (fun func -> if hasHead func then lower reg ids known func else func)
      functions
