(* SSAListPatterns.ml - Specialize list pattern projections using representation facts. *)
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

let tailSource reg = function
  | A.Call (target, [ A.Var source ])
    when named reg target "Darklang.Stdlib.List.__tail_i64" ->
      Some source
  | _ -> None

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
      | Some op -> (
          match tailSource reg op with
          | Some source -> skew reg defs params (A.Var source)
          | None -> false))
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

let resultType state id =
  match M.find_opt id state.types with
  | Some typ -> typ
  | None -> Crash.crash "SSA list projection has no result type"

let blockLabel state =
  (S.Label state.label, { state with label = state.label + 1 })

let path label operations terminator =
  { S.label; parameters = []; operations; terminator }

let jump label operations target values =
  path label operations (S.Jump (target, values))

let loadWord ptr offset = A.RawGet (A.Var ptr, word offset, None)

(* A weight-one digit already points to the right tail. The original call
   returned an owned edge, so retain that suffix before retiring its source. *)
let skewTail source op typ join state =
  let digit, state = fresh AST.TInternalRawPtr state in
  let weight, state = fresh AST.TInt64 state in
  let single, state = fresh AST.TBool state in
  let suffix, state = fresh typ state in
  let retain, state = fresh AST.TUnit state in
  let split, state = fresh typ state in
  let suffixLabel, state = blockLabel state in
  let splitLabel, state = blockLabel state in
  let check =
    [
      (digit, A.ListToRawPtr (A.Var source));
      (weight, loadWord digit 0L);
      (single, A.Prim (A.Eq, A.Var weight, word 1L));
    ]
  in
  let state =
    state
    |> emit
         (jump suffixLabel
            [
              (suffix, loadWord digit 24L);
              ( retain,
                A.RefCountInc (A.Var suffix, 24, MemoryModel.TaggedList, None)
              );
            ]
            join [ A.Var suffix ])
    |> emit (jump splitLabel [ (split, op) ] join [ A.Var split ])
  in
  (check, S.Branch (A.Var single, suffixLabel, splitLabel), state)

(* Only scalar computations and aliases of values produced by the match may
   precede the release. No intervening operation can inspect the old window. *)
let releaseAfterTail types source tailId operations =
  let scalar = function
    | A.Var id ->
        Option.fold ~none:false ~some:EscapeAnalysisFacts.isScalarType
          (M.find_opt id types)
    | A.IntLiteral _ | A.BoolLiteral _ | A.FloatLiteral _ | A.UnitLiteral ->
        true
    | _ -> false
  in
  let rec scan fresh rev = function
    | (id, A.RefCountDec (A.Var released, size, kind, metadata)) :: rest
      when released = source ->
        Some
          (fun retired ->
            List.rev_append rev
              ((id, A.RefCountDec (A.Var retired, size, kind, metadata)) :: rest))
    | ((id, op) as binding) :: rest ->
        let safe =
          match op with
          | A.Atom value | A.TypedAtom (value, _) ->
              scalar value || Set.subset (ANFEffects.cexprTempUses op) fresh
          | A.Prim (_, left, right) -> scalar left && scalar right
          | A.UnaryPrim (_, value) -> scalar value
          | _ -> false
        in
        if safe then scan (Set.add id fresh) (binding :: rev) rest else None
    | [] -> None
  in
  scan (Set.singleton tailId) [] operations

(* The head is already loaded. A unique vector root can advance its slice
   without allocating or transferring an edge to its tree. Move the root's
   owning reference to the result and send an empty list to the old release. *)
let vectorTail source headValue tail typ vectorLabel readHead join state =
  let root, state = fresh AST.TInternalRawPtr state in
  let refs, state = fresh AST.TInt64 state in
  let unique, state = fresh AST.TBool state in
  let checkLength, state = blockLabel state in
  let sharedLabel, state = blockLabel state in
  let reuseLabel, state = blockLabel state in
  let length, state = fresh AST.TInt64 state in
  let hasTail, state = fresh AST.TBool state in
  let start, state = fresh AST.TInt64 state in
  let nextStart, state = fresh AST.TInt64 state in
  let nextLength, state = fresh AST.TInt64 state in
  let storeStart, state = fresh AST.TUnit state in
  let storeLength, state = fresh AST.TUnit state in
  let copied, state = fresh typ state in
  state
  |> emit
       (path vectorLabel
          [
            (headValue, readHead);
            (root, A.ListToRawPtr (A.Var source));
            (refs, loadWord root 32L);
            (unique, A.Prim (A.Eq, A.Var refs, word 1L));
          ]
          (S.Branch (A.Var unique, checkLength, sharedLabel)))
  |> emit
       (path checkLength
          [
            (length, loadWord root 8L);
            (hasTail, A.Prim (A.Neq, A.Var length, word 1L));
          ]
          (S.Branch (A.Var hasTail, reuseLabel, sharedLabel)))
  |> emit
       (jump sharedLabel
          [ (copied, tail) ]
          join
          [ A.Var headValue; A.Var copied; A.Var source ])
  |> emit
       (jump reuseLabel
          [
            (start, loadWord root 0L);
            (nextStart, A.Prim (A.Add, A.Var start, word 1L));
            (nextLength, A.Prim (A.Sub, A.Var length, word 1L));
            (storeStart, A.RawWriteWord (A.Var root, word 0L, A.Var nextStart));
            (storeLength, A.RawWriteWord (A.Var root, word 8L, A.Var nextLength));
          ]
          join
          [ A.Var headValue; A.Var source; word 0L ])

let lower ~specializeTails reg ids known (func : S.functionDef) =
  let defs = definitions func in
  let params = parameters known func.S.id in
  let rec root id =
    match M.find_opt id defs with
    | Some (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _)) ->
        root source
    | _ -> id
  in
  (* Reusing the root pays off across iterations of an owning loop. Tail-call
     detection must first see the unconditional release of the old list. *)
  let ownedLoopTail source tailId operations =
    List.mem source func.S.entryRetained
    &&
    match List.rev operations with
    | (_, A.TailCall (target, args)) :: _ when target = func.S.id ->
        List.exists2
          (fun (param : A.typedParam) arg ->
            param.A.id = source
            && match arg with A.Var id -> root id = tailId | _ -> false)
          func.S.typedParams args
    | _ -> false
  in
  let rec walk state block nonempty rev = function
    | [] -> emit { block with S.operations = List.rev rev } state
    | (id, op) :: rest -> (
        match head reg op with
        | None -> (
            match tailSource reg op with
            | Some source
              when specializeTails && Set.mem source nonempty
                   && skew reg defs params (A.Var source) ->
                let typ = resultType state id in
                let join, state = blockLabel state in
                let check, terminator, state =
                  skewTail source op typ join state
                in
                let state =
                  emit
                    {
                      block with
                      S.operations = List.rev_append rev check;
                      terminator;
                    }
                    state
                in
                walk state
                  { block with S.label = join; parameters = [ { A.id; typ } ] }
                  nonempty [] rest
            | _ -> walk state block nonempty ((id, op) :: rev) rest)
        | Some (source, payload) when skew reg defs params (A.Var source) ->
            let loads, state = loadHead payload source id state in
            walk state block (Set.add source nonempty)
              (List.rev_append loads rev)
              rest
        | Some (source, payload) ->
            (* Splitting after RC preserves the borrow across the join. *)
            let repr =
              match payload with Word -> AST.TInt64 | Float -> AST.TFloat64
            in
            let tag, state = fresh AST.TInt64 state in
            let vector, state = fresh AST.TBool state in
            let skewValue, state = fresh repr state in
            let vectorValue, state = fresh repr state in
            let loads, state = loadHead payload source skewValue state in
            let skewLabel, state = blockLabel state in
            let vectorLabel, state = blockLabel state in
            let join, state = blockLabel state in
            let check =
              [
                (tag, A.Prim (A.BitAnd, A.Var source, word 7L));
                (vector, A.Prim (A.Eq, A.Var tag, word 4L));
              ]
            in
            let name =
              match payload with
              | Word -> "Darklang.Stdlib.List.__vectorGet_i64"
              | Float -> "Darklang.Stdlib.List.__vectorGet_f64"
            in
            let readVector =
              match StringOrder.Map.find_opt name ids with
              | Some target -> A.Call (target, [ A.Var source; word 0L ])
              | None -> op
            in
            let state =
              emit
                {
                  block with
                  S.operations = List.rev_append rev check;
                  terminator = S.Branch (A.Var vector, vectorLabel, skewLabel);
                }
                state
            in
            let headParam = { A.id; typ = resultType state id } in
            let rec reusableTail headAliases aliases = function
              | ((alias, (A.Atom (A.Var ofHead) | A.TypedAtom (A.Var ofHead, _)))
                 as copy)
                :: remaining
                when Set.mem ofHead headAliases ->
                  reusableTail
                    (Set.add alias headAliases)
                    (copy :: aliases) remaining
              | (tailId, tailOp) :: remaining
                when specializeTails
                     && tailSource reg tailOp = Some source
                     && ownedLoopTail source tailId remaining ->
                  Option.map
                    (fun release ->
                      ( tailId,
                        tailOp,
                        fun retired -> List.rev_append aliases (release retired)
                      ))
                    (releaseAfterTail state.types source tailId remaining)
              | _ -> None
            in
            let reusableTail = reusableTail (Set.singleton id) [] rest in
            let state, parameters, rest =
              match reusableTail with
              | None ->
                  ( state
                    |> emit (jump skewLabel loads join [ A.Var skewValue ])
                    |> emit
                         (jump vectorLabel
                            [ (vectorValue, readVector) ]
                            join [ A.Var vectorValue ]),
                    [ headParam ],
                    rest )
              | Some (tailId, tailOp, release) ->
                  let typ = resultType state tailId in
                  let skewTail, state = fresh typ state in
                  let retired, state = fresh typ state in
                  ( state
                    |> emit
                         (jump skewLabel
                            (loads @ [ (skewTail, tailOp) ])
                            join
                            [ A.Var skewValue; A.Var skewTail; A.Var source ])
                    |> vectorTail source vectorValue tailOp typ vectorLabel
                         readVector join,
                    [
                      headParam; { A.id = tailId; typ }; { A.id = retired; typ };
                    ],
                    release retired )
            in
            walk state
              { block with S.label = join; parameters }
              (Set.add source nonempty) [] rest)
  in
  let next =
    M.fold (fun (A.TempId i) _ n -> max i n) func.S.freshValueTypes 4000 + 1
  in
  let label =
    S.LabelMap.fold (fun (S.Label i) _ n -> max i n) func.S.blocks 0 + 1
  in
  let state =
    S.LabelMap.fold
      (fun _ block state -> walk state block Set.empty [] block.S.operations)
      func.S.blocks
      {
        blocks = S.LabelMap.empty;
        types = func.S.freshValueTypes;
        gen = A.VarGen next;
        label;
      }
  in
  { func with S.blocks = state.blocks; freshValueTypes = state.types }

let optimize ~compiledApart ~contracts ids reg functions =
  (* Scalar head loads have a closed read-only sequence that the final
     verifier checks. Tail splitting and vector reuse also transfer storage
     through raw operations. Keep those calls typed at consuming boundaries. *)
  let transfers (func : S.functionDef) =
    let consumes id =
      match FunctionIdMap.tryFind id contracts with
      | Some (signature : OwnedIR.callSignature) ->
          List.mem OwnedIR.ConsumedCallParameter signature.OwnedIR.parameters
      | None -> false
    in
    consumes func.S.id
    || S.LabelMap.exists
         (fun _ block ->
           List.exists
             (function
               | _, (A.Call (target, _) | A.TailCall (target, _)) ->
                   consumes target
               | _ -> false)
             block.S.operations)
         func.S.blocks
  in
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
      (fun func ->
        if hasHead func then
          lower ~specializeTails:(not (transfers func)) reg ids known func
        else func)
      functions
