(*
   Each copied value receives a fresh identity. Single-block callees stay in
   the caller's block so ownership cleanup can follow the remaining effects.
   Multi-block callees use a typed continuation. Small scalar Option projections
   may copy that continuation at each return to expose branch-local values.
*)
(* SSAInlining.ml - Inline eligible typed SSA functions at direct call sites. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module I = InliningCommon
module M = I.TempMap
module Set = ANFEffects.TempSet

module Labels = Stdlib.Set.Make (struct
  type t = S.label

  let compare (S.Label left) (S.Label right) = Int.compare left right
end)

module IndexMap = ANFConstants.IntMap

type origin = Local | External | CallbackPredicate

type candidate = {
  source : S.functionDef;
  body : S.functionDef;
  size : int;
  isRecursive : bool;
  hasClosures : bool;
  hasTailCalls : bool;
  origin : origin;
}

type state = {
  func : S.functionDef;
  nextValue : int;
  nextLabel : int;
  processed : Set.t;
  depths : int M.t;
  (* Operations a caller may still gain from inlined loops and continuations
     copied per return. Each copy can hold calls whose returns copy it
     again. The shared budget bounds growth across nested copies. *)
  copyBudget : int;
}

let continuationCopyBudget = 4096

let addInt left right =
  Int32.to_int (Int32.add (Int32.of_int left) (Int32.of_int right))

let mulInt left right =
  Int32.to_int (Int32.mul (Int32.of_int left) (Int32.of_int right))

let exists predicate = function Some value -> predicate value | None -> false

let nextValue state typ =
  let id = A.TempId state.nextValue in
  ( id,
    {
      state with
      nextValue = addInt state.nextValue 1;
      func =
        {
          state.func with
          S.freshValueTypes = M.add id typ state.func.S.freshValueTypes;
        };
    } )

let nextLabel state =
  (S.Label state.nextLabel, { state with nextLabel = addInt state.nextLabel 1 })

let valueType (func : S.functionDef) id =
  match M.find_opt id func.S.freshValueTypes with
  | Some typ -> typ
  | None ->
      let (A.TempId index) = id in
      Crash.crash
        ("SSA inlining lost the type of TempId " ^ string_of_int index ^ " in '"
       ^ func.S.name ^ "'")

let requiredTemp id mapping =
  match M.find_opt id mapping with
  | Some value -> value
  | None -> Crash.crash "SSA inlining lost a verified mapping"

let requiredLabel id mapping =
  match S.LabelMap.find_opt id mapping with
  | Some value -> value
  | None -> Crash.crash "SSA inlining lost a verified mapping"

let requiredIndex id mapping =
  match IndexMap.find_opt id mapping with
  | Some value -> value
  | None -> Crash.crash "SSA inlining lost a verified mapping"

let renameAtom = I.renameAtom

let renameTerminator labels mapping continuation = function
  | S.Return atom -> S.Jump (continuation, [ renameAtom mapping atom ])
  | S.Jump (target, args) ->
      let target =
        match S.LabelMap.find_opt target labels with
        | Some label -> label
        | None -> Crash.crash "SSA inlining lost a callee jump target"
      in
      S.Jump (target, List.map (renameAtom mapping) args)
  | S.Branch (condition, yes, no) ->
      let label old =
        match S.LabelMap.find_opt old labels with
        | Some value -> value
        | None -> Crash.crash "SSA inlining lost a callee branch target"
      in
      S.Branch (renameAtom mapping condition, label yes, label no)

let initialState (func : S.functionDef) =
  {
    func;
    nextValue =
      addInt
        (M.fold
           (fun (A.TempId id) _ largest -> max largest id)
           func.S.freshValueTypes 4000)
        1;
    nextLabel =
      addInt
        (S.LabelMap.fold
           (fun (S.Label id) _ largest -> max largest id)
           func.S.blocks 0)
        1;
    processed = Set.empty;
    depths = M.empty;
    copyBudget = continuationCopyBudget;
  }

(* Keep the prefix reversed for rev_append and share the untouched suffix.
   A queued call always names an existing operation in the current block. *)
let splitAtOperation index operations =
  let rec split before index = function
    | [] -> Crash.crash "SSA inlining lost a pending call"
    | _ :: after when index = 0 -> (before, after)
    | op :: rest -> split (op :: before) (index - 1) rest
  in
  split [] index operations

type boundedLoop = {
  parameters : A.tempId list;
  inductionIndex : int;
  bound : int64;
  exit : A.atom;
  iteration : (A.tempId * A.cExpr) list;
  recursiveArguments : A.atom list;
}

let boundedPrimitive = function
  | A.Atom _ | A.TypedAtom (_, AST.TInt64) | A.Prim _ | A.UnaryPrim _ -> true
  | _ -> false

let tryBoundedLoop candidate =
  let source = candidate.source in
  let block label = S.LabelMap.find_opt label source.S.blocks in
  let iteration (body : S.block) =
    match List.rev body.S.operations, body.S.terminator with
    | (id, A.Call (name, args)) :: reversed, S.Return (A.Var returned)
      when name = source.S.id && id = returned && body.S.parameters = []
           && List.for_all (fun (_, operation) -> boundedPrimitive operation) reversed ->
        Some (List.rev reversed, args)
    | _ -> None
  in
  match
    ( List.for_all
        (fun (param : A.typedParam) -> param.A.typ = AST.TInt64)
        source.S.typedParams,
      source.S.returnType,
      block source.S.entry )
  with
  | ( true,
      AST.TInt64,
      Some { S.operations = [ (guard, A.Prim (A.Gte, A.Var induction, A.IntLiteral (A.Int64 bound))) ];
             terminator = S.Branch (A.Var condition, yes, no); _ } )
    when guard = condition -> (
      match block yes, Option.bind (block no) iteration with
      | Some { S.operations = []; parameters = []; terminator = S.Return exit; _ }, Some (bindings, args) -> (
      let parameters =
        List.map (fun (param : A.typedParam) -> param.A.id) source.S.typedParams
      in
      let index = List.find_index (( = ) induction) parameters in
      match index with
      | Some index
        when List.length args = List.length parameters
             &&
             match exit with
             | A.Var id -> List.mem id parameters
             | A.IntLiteral _ -> true
             | _ -> false ->
          let advances =
            match List.nth args index with
            | A.Var next ->
                List.exists
                  (fun (id, operation) ->
                    id = next
                    && operation
                       = A.Prim
                           (A.Add, A.Var induction, A.IntLiteral (A.Int64 1L)))
                  bindings
            | _ -> false
          in
          if advances then
            Some
              {
                parameters;
                inductionIndex = index;
                bound;
                exit;
                iteration = bindings;
                recursiveArguments = args;
              }
          else None
      | _ -> None)
      | _ -> None)
  | _ -> None

let boundedTripCount maximum start bound =
  let rec count current completed =
    if current >= bound then Some completed
    else if completed = maximum || current = Int64.max_int then None
    else count (Int64.add current 1L) (addInt completed 1)
  in
  count start 0

let substituteAtom mapping = function
  | A.Var id as atom -> Option.value ~default:atom (M.find_opt id mapping)
  | atom -> atom

let substituteBounded mapping = function
  | A.Atom atom -> A.Atom (substituteAtom mapping atom)
  | A.TypedAtom (atom, typ) -> A.TypedAtom (substituteAtom mapping atom, typ)
  | A.Prim (op, left, right) ->
      A.Prim (op, substituteAtom mapping left, substituteAtom mapping right)
  | A.UnaryPrim (op, atom) -> A.UnaryPrim (op, substituteAtom mapping atom)
  | _ ->
      Crash.crash
        "SSA inlining encountered an unsupported bounded-loop operation"

let renameCallerTerminator labels mapping = function
  | S.Return atom -> S.Return (renameAtom mapping atom)
  | S.Jump (label, args) ->
      S.Jump
        ( Option.value ~default:label (S.LabelMap.find_opt label labels),
          List.map (renameAtom mapping) args )
  | S.Branch (condition, yes, no) ->
      S.Branch
        ( renameAtom mapping condition,
          Option.value ~default:yes (S.LabelMap.find_opt yes labels),
          Option.value ~default:no (S.LabelMap.find_opt no labels) )

let terminatorUses id = function
  | S.Return atom -> ANFEffects.atomsUseTemp id [ atom ]
  | S.Jump (_, args) -> ANFEffects.atomsUseTemp id args
  | S.Branch (condition, _, _) -> ANFEffects.atomsUseTemp id [ condition ]

let terminatorUsesAny ids terminator =
  let used = function A.Var id -> Set.mem id ids | _ -> false in
  match terminator with
  | S.Return atom | S.Branch (atom, _, _) -> used atom
  | S.Jump (_, args) -> List.exists used args

let successors = function
  | S.Return _ -> []
  | S.Jump (label, _) -> [ label ]
  | S.Branch (_, yes, no) -> [ yes; no ]

let reachable (func : S.functionDef) excluded start =
  let rec visit seen = function
    | [] -> seen
    | label :: rest when Labels.mem label seen || Some label = excluded ->
        visit seen rest
    | label :: rest -> (
        match S.LabelMap.find_opt label func.S.blocks with
        | Some block ->
            visit (Labels.add label seen) (successors block.S.terminator @ rest)
        | None -> Crash.crash "SSA inlining found a missing caller block")
  in
  visit Labels.empty [ start ]

let regionWithin budget (func : S.functionDef) (block : S.block) result after
    returns =
  let region =
    Labels.remove block.S.label
      (Labels.diff
         (reachable func None block.S.label)
         (reachable func (Some block.S.label) func.S.entry))
  in
  let blocks =
    List.map
      (fun label -> requiredLabel label func.S.blocks)
      (Labels.elements region)
  in
  let definitions =
    Set.of_list
      ((result :: List.map fst after)
      @ List.concat_map
          (fun body ->
            List.map
              (fun (param : A.typedParam) -> param.A.id)
              body.S.parameters
            @ List.map fst body.S.operations)
          blocks)
  in
  let outside =
    S.LabelMap.exists
      (fun label body ->
        label <> block.S.label
        && (not (Labels.mem label region))
        && (List.exists
              (fun (_, operation) ->
                ANFEffects.foldCExprTempIds
                  (fun id found -> found || Set.mem id definitions)
                  operation false)
              body.S.operations
           || terminatorUsesAny definitions body.S.terminator))
      func.S.blocks
  in
  let size =
    addInt
      (addInt 1 (List.length after))
      (List.fold_left
         (fun total body ->
           addInt total (addInt 1 (List.length body.S.operations)))
         0 blocks)
  in
  let cost = mulInt (addInt returns (-1)) size in
  if returns > 1 && cost <= 1024 && cost <= budget && not outside then
    Some (blocks, cost)
  else None

(* Finding the region walks the whole caller, so skip it when no copy fits. *)
let continuationRegion budget func block result after returns =
  if returns <= 1 || budget <= 0 then None
  else regionWithin budget func block result after returns

let canShareLargeContinuation = function
  | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8 | AST.TUInt16
  | AST.TUInt32 | AST.TUInt64 | AST.TBool | AST.TDateTime | AST.TUnit
  | AST.TInternalRawPtr ->
      true
  | _ -> false

type projectionPlan = {
  returns : A.atom list M.t;
  parameters : A.typedParam list;
  remaining : (A.tempId * A.cExpr) list;
}

let scalarType = function
  | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8 | AST.TUInt16
  | AST.TUInt32 | AST.TUInt64 | AST.TBool | AST.TFloat64 | AST.TDateTime
  | AST.TUnit | AST.TNever | AST.TInternalRawPtr ->
      true
  | _ -> false

let tryLast values =
  match List.rev values with head :: _ -> Some head | [] -> None

(* The error payload of a numeric conversion can be an enum encoded as
   an integer. Only accept that representation when the literal is present. *)
let scalarBox typ desc fields =
  desc.A.valueType = typ
  &&
  match (desc.A.fields, fields) with
  | [ (_, AST.TInt64); (_, payload) ], [ A.IntLiteral _; value ] -> (
      EscapeAnalysisFacts.isScalarType payload
      ||
      match (payload, value) with
      | AST.TSum _, A.IntLiteral _ -> true
      | _ -> false)
  | _ -> false

let returnsScalarBoxes (func : S.functionDef) =
  match func.S.returnType with
  | AST.TSum _ ->
      S.LabelMap.for_all
        (fun _ block ->
          match block.S.terminator with
          | S.Return (A.Var returned) -> (
              match tryLast block.S.operations with
              | Some (id, A.RecordAlloc (desc, fields)) ->
                  id = returned && scalarBox func.S.returnType desc fields
              | _ -> false)
          | S.Return _ -> false
          | _ -> true)
        func.S.blocks
  | _ -> false

(* The bounded continuation copy puts each match beside its constructor,
   allowing scalar replacement to eliminate the box and its ownership work. *)
let projectedSum config candidate func result siteCount =
  candidate.size <= config.I.maxProjectedInlineSize
  && siteCount <= config.I.maxProjectedInlineSites
  && returnsScalarBoxes candidate.body
  && SSAEscapeAnalysis.hasOnlyLocalAggregateUses func result

let eligibleProjectedResult candidate (config : I.inliningConfig) =
  let returned =
    S.LabelMap.bindings candidate.body.S.blocks
    |> List.filter_map (fun (_, block) ->
        match (tryLast block.S.operations, block.S.terminator) with
        | Some (tuple, A.TupleAlloc fields), S.Return (A.Var id) when tuple = id
          ->
            Some fields
        | _, S.Return _ -> Some []
        | _ -> None)
  in
  let bindings =
    S.LabelMap.fold
      (fun _ block known ->
        List.fold_left
          (fun values (id, operation) -> M.add id operation values)
          known block.S.operations)
      candidate.body.S.blocks M.empty
  in
  match (candidate.body.S.returnType, returned) with
  | AST.TTuple elements, [ fields ] when fields <> [] ->
      let ids =
        List.filter_map (function A.Var id -> Some id | _ -> None) fields
      in
      let freshRecords =
        List.length ids = List.length fields
        && Set.cardinal (Set.of_list ids) = List.length ids
        && List.for_all
             (fun id ->
               match M.find_opt id bindings with
               | Some (A.RecordAlloc (descriptor, _))
               | Some (A.RecordClone (descriptor, _, _)) ->
                   List.for_all
                     (fun (_, typ) -> scalarType typ)
                     descriptor.A.fields
               | _ -> false)
             ids
      in
      candidate.size <= config.I.maxProjectedInlineSize
      && (not candidate.isRecursive) && (not candidate.hasClosures)
      && (not candidate.hasTailCalls)
      && (List.for_all scalarType elements || freshRecords)
  | _ -> false

let tryProjectedPlan (config : I.inliningConfig) (func : S.functionDef)
    (block : S.block) index result siteCount candidate =
  if
    candidate.origin <> Local
    || siteCount > config.I.maxProjectedInlineSites
    || not (eligibleProjectedResult candidate config)
  then None
  else
    let after = List.drop (index + 1) block.S.operations in
    let returns =
      S.LabelMap.bindings candidate.body.S.blocks
      |> List.filter_map (fun (_, body) ->
          match (tryLast body.S.operations, body.S.terminator) with
          | Some (tuple, A.TupleAlloc fields), S.Return (A.Var returned)
            when tuple = returned ->
              Some (tuple, fields)
          | _, S.Return _ -> Some (A.TempId (-1), [])
          | _ -> None)
    in
    let outside =
      S.LabelMap.exists
        (fun label body ->
          label <> block.S.label
          && (List.exists
                (fun (_, operation) ->
                  ANFEffects.cexprUsesTemp result operation)
                body.S.operations
             || terminatorUses result body.S.terminator))
        func.S.blocks
    in
    match (returns, candidate.body.S.returnType) with
    | [ (tupleId, fields) ], AST.TTuple types
      when tupleId <> A.TempId (-1)
           && List.length fields = List.length types
           && not outside ->
        let rec projections found aliases kept = function
          | (id, A.TupleGet (A.Var source, index)) :: tail when source = result
            ->
              projections ((index, id) :: found) (Set.add id aliases) kept tail
          | (id, (A.TypedAtom (A.Var source, _) as operation)) :: tail
            when Set.mem source aliases ->
              projections found (Set.add id aliases) ((id, operation) :: kept)
                tail
          | rest -> (List.rev found, List.rev kept @ rest)
        in
        let found, remaining = projections [] Set.empty [] after in
        let indexes = List.sort Int.compare (List.map fst found) in
        let expected = List.init (List.length types) Fun.id in
        let used =
          List.exists
            (fun (_, operation) -> ANFEffects.cexprUsesTemp result operation)
            remaining
          || terminatorUses result block.S.terminator
        in
        if indexes <> expected || used then None
        else
          let ids = IndexMap.of_list found in
          let parameters =
            List.mapi
              (fun index typ -> { A.id = requiredIndex index ids; typ })
              types
          in
          Some { returns = M.singleton tupleId fields; parameters; remaining }
    | _ -> None

(* Redirect only direct self calls that produce the entire return value.
   The cloned entry will have parameters, so no old edge may target it. *)
let tupleLoop (fn : S.functionDef) elements =
  let self = function
    | _, (A.Call (target, _) | A.BorrowedCall (target, _)) -> target = fn.S.id
    | _ -> false
  in
  let rec scan exits loops blocks = function
    | [] ->
        if loops && not (M.is_empty exits) then
          Some ({ fn with S.blocks }, exits)
        else None
    | (label, (block : S.block)) :: rest -> (
        let keep exits loops block =
          scan exits loops (S.LabelMap.add label block blocks) rest
        in
        match block.S.terminator with
        | S.Return (A.Var returned) -> (
            match List.rev block.S.operations with
            | (id, A.Call (target, args)) :: rev
              when id = returned && target = fn.S.id
                   && List.length args = List.length fn.S.typedParams
                   && not (List.exists self rev) ->
                keep exits true
                  {
                    block with
                    S.operations = List.rev rev;
                    terminator = S.Jump (fn.S.entry, args);
                  }
            | (id, A.TupleAlloc fields) :: rev
              when id = returned
                   && List.length fields = List.length elements
                   && not (List.exists self rev) ->
                keep (M.add id fields exits) loops block
            | _ -> None)
        | S.Jump (target, _) when target = fn.S.entry -> None
        | S.Branch (_, yes, no) when yes = fn.S.entry || no = fn.S.entry -> None
        | (S.Jump _ | S.Branch _) when not (List.exists self block.S.operations)
          ->
            keep exits loops block
        | _ -> None)
  in
  match S.LabelMap.find_opt fn.S.entry fn.S.blocks with
  | Some { S.parameters = []; _ }
    when fn.S.entryRetained = [] && fn.S.returnOwnership = A.OwnedReturn ->
      scan M.empty false S.LabelMap.empty (S.LabelMap.bindings fn.S.blocks)
  | _ -> None

(* Inlined destructuring may read a field more than once, including for
   wildcard patterns. Give it one continuation parameter and keep repeated
   reads as local aliases, so every subsequent use remains visible to RC. *)
let tryLoopProjection func (block : S.block) index result elements =
  let after = List.drop (index + 1) block.S.operations in
  let rec collect aliases reads remaining = function
    | [] ->
        let uses (_, op) =
          ANFEffects.foldCExprTempIds
            (fun id used -> used || Set.mem id aliases)
            op false
        in
        let escapes =
          List.exists uses remaining
          || S.LabelMap.exists
               (fun label other ->
                 terminatorUsesAny aliases other.S.terminator
                 || label <> block.S.label
                    && List.exists uses other.S.operations)
               func.S.blocks
        in
        if escapes || IndexMap.cardinal reads <> List.length elements then None
        else
          let parameters = List.map snd (IndexMap.bindings reads) in
          Some (parameters, List.rev remaining)
    | (id, (A.Atom (A.Var src) | A.TypedAtom (A.Var src, _))) :: rest
      when Set.mem src aliases && valueType func src = valueType func id ->
        collect (Set.add id aliases) reads remaining rest
    | (id, A.TupleGet (A.Var source, field)) :: rest
      when Set.mem source aliases && field >= 0 -> (
        match List.nth_opt elements field with
        | Some typ when valueType func id = typ -> (
            match IndexMap.find_opt field reads with
            | None ->
                collect aliases
                  (IndexMap.add field { A.id; typ } reads)
                  remaining rest
            | Some param ->
                let copy = (id, A.Atom (A.Var param.A.id)) in
                collect aliases reads (copy :: remaining) rest)
        | _ -> None)
    | op :: rest -> collect aliases reads (op :: remaining) rest
  in
  collect (Set.singleton result) IndexMap.empty [] after

let tryExpandBoundedCall (config : I.inliningConfig) state (block : S.block)
    index result args candidate =
  match tryBoundedLoop candidate with
  | Some loop when List.length args = List.length loop.parameters -> (
      match List.nth args loop.inductionIndex with
      | A.IntLiteral (A.Int64 start) -> (
          match
            boundedTripCount config.I.maxBoundedLoopIterations start loop.bound
          with
          | Some rounds
            when mulInt rounds (List.length loop.iteration)
                 <= config.I.maxBoundedLoopExpansion
                 && List.for_all
                      (fun (id, _) -> M.mem id candidate.body.S.freshValueTypes)
                      loop.iteration ->
              let rec expand remaining args reversed state =
                let values = M.of_list (List.combine loop.parameters args) in
                if remaining = 0 then
                  (List.rev reversed, substituteAtom values loop.exit, state)
                else
                  let cloned, mapping, state =
                    List.fold_left
                      (fun (cloned, mapping, state) (old, operation) ->
                        let fresh, state =
                          nextValue state (valueType candidate.body old)
                        in
                        let renamed = substituteBounded mapping operation in
                        ( (fresh, renamed) :: cloned,
                          M.add old (A.Var fresh) mapping,
                          state ))
                      ([], values, state) loop.iteration
                  in
                  let args =
                    List.map (substituteAtom mapping) loop.recursiveArguments
                  in
                  expand (remaining - 1) args (cloned @ reversed) state
              in
              let expanded, returned, state = expand rounds args [] state in
              let before, after =
                splitAtOperation index block.S.operations
              in
              let replacement =
                {
                  block with
                  S.operations =
                    List.rev_append before
                      (expanded @ ((result, A.Atom returned) :: after));
                }
              in
              Some
                {
                  state with
                  func =
                    {
                      state.func with
                      S.blocks =
                        S.LabelMap.add block.S.label replacement
                          state.func.S.blocks;
                    };
                }
          | _ -> None)
      | _ -> None)
  | _ -> None

let bindParameters parameters args state =
  List.fold_left2
    (fun (mapping, bindings, state) (param : A.typedParam) argument ->
      match argument with
      | A.Var id -> (M.add param.A.id id mapping, bindings, state)
      | atom ->
          let id, state = nextValue state param.A.typ in
          (M.add param.A.id id mapping, bindings @ [ (id, A.Atom atom) ], state))
    (M.empty, [], state) parameters args

(*
   SSA labels are assigned before nested branches are traversed;
   allocate continuation copies in return-substitution order.
*)
let cloneAt state (block : S.block) index result args candidate depth projection
    =
  let before, after = splitAtOperation index block.S.operations in
  let after =
    Option.fold ~none:after ~some:(fun plan -> plan.remaining) projection
  in
  let parameterMapping, bindings, state =
    if candidate.isRecursive then (M.empty, [], state)
    else bindParameters candidate.body.S.typedParams args state
  in
  (* The loop header receives fresh block parameters. Binding them to the
     initial arguments would incorrectly carry the first values on backedges. *)
  let parameters (body : S.block) =
    if candidate.isRecursive && body.S.label = candidate.body.S.entry then
      candidate.body.S.typedParams
    else body.S.parameters
  in
  let labels, state =
    S.LabelMap.fold
      (fun old _ (labels, state) ->
        let fresh, state = nextLabel state in
        (S.LabelMap.add old fresh labels, state))
      candidate.body.S.blocks (S.LabelMap.empty, state)
  in
  let definitions =
    S.LabelMap.bindings candidate.body.S.blocks
    |> List.concat_map (fun (_, body) ->
        List.map (fun (param : A.typedParam) -> param.A.id) (parameters body)
        @ List.map fst body.S.operations)
  in
  let returnedValues =
    Set.of_list
      (S.LabelMap.bindings candidate.body.S.blocks
      |> List.filter_map (fun (_, body) ->
          match body.S.terminator with
          | S.Return (A.Var id) -> Some id
          | _ -> None))
  in
  let mapping, state =
    List.fold_left
      (fun (mapping, state) old ->
        let typ =
          if Set.mem old returnedValues then candidate.body.S.returnType
          else valueType candidate.body old
        in
        let id, state = nextValue state typ in
        (M.add old id mapping, state))
      (parameterMapping, state) definitions
  in
  let continuation, state = nextLabel state in
  let remapParameter (param : A.typedParam) =
    match M.find_opt param.A.id mapping with
    | Some id -> { param with A.id }
    | None -> Crash.crash "SSA inlining lost a block parameter"
  in
  let clonedBlocks =
    S.LabelMap.bindings candidate.body.S.blocks
    |> List.map (fun (old, body) ->
        let label =
          match S.LabelMap.find_opt old labels with
          | Some label -> label
          | None -> Crash.crash "SSA inlining lost a callee block"
        in
        let operations =
          List.filter_map
            (fun (old, operation) ->
              if exists (fun plan -> M.mem old plan.returns) projection then None
              else
                let id =
                  match M.find_opt old mapping with
                  | Some id -> id
                  | None -> Crash.crash "SSA inlining lost a callee value"
                in
                Some (id, I.renameCExpr mapping operation))
            body.S.operations
        in
        let terminator =
          match (projection, body.S.terminator) with
          | Some plan, S.Return (A.Var returned) ->
              let fields = requiredTemp returned plan.returns in
              S.Jump (continuation, List.map (renameAtom mapping) fields)
          | _ -> renameTerminator labels mapping continuation body.S.terminator
        in
        ( label,
          {
            S.label;
            parameters = List.map remapParameter (parameters body);
            operations;
            terminator;
          } ))
  in
  let entry =
    match S.LabelMap.find_opt candidate.body.S.entry labels with
    | Some label -> label
    | None -> Crash.crash "SSA inlining lost a callee entry"
  in
  let source =
    {
      block with
      S.operations = List.rev_append before bindings;
      terminator = S.Jump (entry, (if candidate.isRecursive then args else []));
    }
  in
  let continuationBlock : S.block =
    {
      S.label = continuation;
      parameters =
        Option.fold
          ~none:[ { A.id = result; typ = candidate.body.S.returnType } ]
          ~some:(fun (plan : projectionPlan) -> plan.parameters)
          projection;
      operations = after;
      terminator = block.S.terminator;
    }
  in
  let blocks =
    List.fold_left
      (fun blocks (label, cloned) -> S.LabelMap.add label cloned blocks)
      (S.LabelMap.add continuation continuationBlock
         (S.LabelMap.add block.S.label source state.func.S.blocks))
      clonedBlocks
  in
  (* Keep calls inside a copied loop intact. Expanding them can duplicate
     the loop's exits and hide an input transfer behind an unrelated join. *)
  let depths, processed =
    List.fold_left
      (fun acc (_, cloned) ->
        List.fold_left
          (fun (depths, processed) (id, _) ->
            if candidate.isRecursive then (depths, Set.add id processed)
            else (M.add id (addInt depth 1) depths, processed))
          acc cloned.S.operations)
      (state.depths, Set.add result state.processed)
      clonedBlocks
  in
  let resultState =
    {
      state with
      func =
        {
          state.func with
          S.blocks;
          freshValueTypes =
            M.add result candidate.body.S.returnType
              state.func.S.freshValueTypes;
        };
      depths;
      processed;
    }
  in
  let returns =
    List.filter_map
      (fun (label, cloned) ->
        match cloned.S.terminator with
        | S.Jump (target, [ _ ]) when target = continuation -> Some label
        | _ -> None)
      clonedBlocks
  in
  match
    ( projection,
      continuationRegion state.copyBudget state.func block result after
        (List.length returns) )
  with
  | None, Some (region, cost) ->
      let copied =
        List.fold_left
          (fun state returnLabel ->
            let returnBlock = requiredLabel returnLabel state.func.S.blocks in
            let returned =
              match returnBlock.S.terminator with
              | S.Jump (target, [ atom ]) when target = continuation -> atom
              | _ -> Crash.crash "SSA inlining lost a copied return"
            in
            let alias, state = nextValue state candidate.body.S.returnType in
            let labels, state =
              List.fold_left
                (fun (labels, state) original ->
                  let fresh, state = nextLabel state in
                  (S.LabelMap.add original.S.label fresh labels, state))
                (S.LabelMap.empty, state) region
            in
            let originals =
              List.map fst after
              @ List.concat_map
                  (fun body ->
                    List.map
                      (fun (param : A.typedParam) -> param.A.id)
                      body.S.parameters
                    @ List.map fst body.S.operations)
                  region
            in
            let mapping, state =
              List.fold_left
                (fun (mapping, state) old ->
                  let fresh, state =
                    nextValue state (valueType state.func old)
                  in
                  ( M.add old fresh mapping,
                    {
                      state with
                      depths =
                        M.add fresh
                          (Option.value ~default:0
                             (M.find_opt old resultState.depths))
                          state.depths;
                    } ))
                (M.singleton result alias, state)
                originals
            in
            let renameOperations operations =
              List.map
                (fun (old, operation) ->
                  (requiredTemp old mapping, I.renameCExpr mapping operation))
                operations
            in
            let regionCopies =
              List.map
                (fun original ->
                  let label = requiredLabel original.S.label labels in
                  ( label,
                    {
                      S.label;
                      parameters =
                        List.map
                          (fun (param : A.typedParam) ->
                            {
                              param with
                              A.id = requiredTemp param.A.id mapping;
                            })
                          original.S.parameters;
                      operations = renameOperations original.S.operations;
                      terminator =
                        renameCallerTerminator labels mapping
                          original.S.terminator;
                    } ))
                region
            in
            let returningBlock =
              {
                returnBlock with
                S.operations =
                  returnBlock.S.operations
                  @ [ (alias, A.Atom returned) ]
                  @ renameOperations after;
                terminator =
                  renameCallerTerminator labels mapping block.S.terminator;
              }
            in
            let blocks =
              List.fold_left
                (fun blocks (label, copied) ->
                  S.LabelMap.add label copied blocks)
                (S.LabelMap.add returnLabel returningBlock state.func.S.blocks)
                regionCopies
            in
            let processed =
              M.fold
                (fun old fresh processed ->
                  if Set.mem old resultState.processed then
                    Set.add fresh processed
                  else processed)
                mapping state.processed
            in
            { state with processed; func = { state.func with S.blocks } })
          resultState (List.rev returns)
      in
      let blocks =
        List.fold_left
          (fun blocks body -> S.LabelMap.remove body.S.label blocks)
          (S.LabelMap.remove continuation copied.func.S.blocks)
          region
      in
      {
        copied with
        func = { copied.func with S.blocks };
        copyBudget = copied.copyBudget - cost;
      }
  | _ -> resultState

let rec collectCalls processed index pending = function
  | [] -> pending
  | (id, A.Call (name, args)) :: rest when not (Set.mem id processed) ->
      collectCalls processed (index + 1) ((index, id, name, args) :: pending) rest
  | _ :: rest -> collectCalls processed (index + 1) pending rest

let cloneLinearAt state (block : S.block) index result args candidate depth
    projection pending =
  match S.LabelMap.bindings candidate.body.S.blocks with
  | [ (label, body) ]
    when label = candidate.body.S.entry && body.S.parameters = [] -> (
      match body.S.terminator with
      | S.Return returned ->
          let before, after = splitAtOperation index block.S.operations in
          let after =
            Option.fold ~none:after
              ~some:(fun plan -> plan.remaining)
              projection
          in
          let mapping, bindings, state =
            bindParameters candidate.body.S.typedParams args state
          in
          let mapping, state =
            List.fold_left
              (fun (mapping, state) (old, _) ->
                let id, state =
                  nextValue state (valueType candidate.body old)
                in
                (M.add old id mapping, state))
              (mapping, state) body.S.operations
          in
          let operations =
            List.filter_map
              (fun (old, operation) ->
                if exists (fun plan -> M.mem old plan.returns) projection then None
                else
                  Some
                    (requiredTemp old mapping, I.renameCExpr mapping operation))
              body.S.operations
          in
          let resultOperations =
            match projection with
            | Some plan ->
                let fields =
                  match returned with
                  | A.Var id -> requiredTemp id plan.returns
                  | _ -> Crash.crash "Projected tuple has no result identity"
                in
                List.map2
                  (fun (param : A.typedParam) field ->
                    (param.A.id, A.Atom (renameAtom mapping field)))
                  plan.parameters fields
            | None -> [ (result, A.Atom (renameAtom mapping returned)) ]
          in
          let replacement =
            {
              block with
              S.operations =
                List.rev_append before
                  (bindings @ operations @ resultOperations @ after);
            }
          in
          (* Calls are visited back to front. The pending prefix keeps its
             indices, and only the cloned body can add calls. Its fresh IDs
             have never been processed. Bindings and results are aliases. *)
          let pending =
            collectCalls Set.empty (index + List.length bindings) pending operations
          in
          let depths =
            List.fold_left
              (fun depths (id, op) ->
                match op with
                | A.Call _ -> M.add id (addInt depth 1) depths
                | _ -> depths)
              state.depths operations
          in
          let state =
            {
              state with
              func =
                {
                  state.func with
                  S.blocks =
                    S.LabelMap.add block.S.label replacement state.func.S.blocks;
                };
              depths;
              processed = Set.add result state.processed;
            }
          in
          Some (state, replacement, pending)
      | _ -> None)
  | _ -> None

let callSitesInBlock processed (block : S.block) =
  collectCalls processed 0 [] block.S.operations

(*
   Queue each block's reverse-ordered pending sites. Declined calls consume the
   worklist directly; only replaced/new blocks need operand discovery again.
*)
let refreshCallSites state previous =
  S.LabelMap.fold
    (fun label block sites ->
      match S.LabelMap.find_opt label previous with
      | Some (original, pending) when original == block ->
          S.LabelMap.add label (block, pending) sites
      | _ -> (
          match callSitesInBlock state.processed block with
          | [] -> sites
          | pending -> S.LabelMap.add label (block, pending) sites))
    state.func.S.blocks S.LabelMap.empty

let countExternalCalls externals (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block count ->
      List.fold_left
        (fun count (_, operation) ->
          match operation with
          | (A.Call (name, _) | A.BorrowedCall (name, _))
            when FunctionIdMap.containsKey name externals ->
              addInt count 1
          | _ -> count)
        count block.S.operations)
    func.S.blocks 0

let mandatoryExternal candidate =
  match candidate.source.S.typedParams,
        S.LabelMap.find_opt candidate.source.S.entry candidate.source.S.blocks with
  | [], Some { S.operations = []; terminator =
        S.Return (A.IntLiteral _ | A.BoolLiteral _ | A.FloatLiteral _ |
                  A.StringLiteral _ | A.UnitLiteral); _ } -> true
  | _ -> false

(* A specialized wrapper can put a library identity function at the depth
   limit. Substituting its argument adds no calls, even at that depth. *)
let isExternalIdentity candidate =
  candidate.origin = External && candidate.size = 0
  &&
  match candidate.body.S.typedParams,
        S.LabelMap.find_opt candidate.body.S.entry candidate.body.S.blocks with
  | [ param ], Some { S.terminator = S.Return (A.Var id); _ } ->
      param.A.id = id
  | _ -> false

(* A buffer view and an optional index adjustment only form the address
   of the returned byte. Charge one load against the ordinary call budget,
   keeping the actual operation count for duplication and expansion limits. *)
let isByteReader (fn : S.functionDef) =
  match S.LabelMap.find_opt fn.S.entry fn.S.blocks with
  | Some { S.operations; terminator = S.Return (A.Var result); _ }
    when S.LabelMap.cardinal fn.S.blocks = 1 -> (
      match operations with
      | [
          (ptr, (A.StringToRawPtr _ | A.BlobToRawPtr _));
          (byte, A.RawGetByte (A.Var base, _));
        ] ->
          ptr = base && byte = result
      | [
          (ptr, (A.StringToRawPtr _ | A.BlobToRawPtr _));
          (index, A.Prim ((A.Add | A.Sub), _, _));
          (byte, A.RawGetByte (A.Var base, A.Var offset));
        ]
      | [
          (index, A.Prim ((A.Add | A.Sub), _, _));
          (ptr, (A.StringToRawPtr _ | A.BlobToRawPtr _));
          (byte, A.RawGetByte (A.Var base, A.Var offset));
        ] ->
          ptr = base && index = offset && byte = result
      | _ -> false)
  | _ -> false

let fitsOrdinarySize candidate (config : I.inliningConfig) =
  candidate.size <= config.I.maxFunctionSize
  || (config.I.maxFunctionSize > 0 && candidate.size <= 3
     && isByteReader candidate.body)

let shouldInline candidate (config : I.inliningConfig) depth func result
    siteCount =
  let ordinary =
    match candidate.origin with
    | CallbackPredicate -> true
    | Local -> fitsOrdinarySize candidate config
    | External ->
        fitsOrdinarySize candidate config
        && S.LabelMap.cardinal candidate.body.S.blocks = 1
  in
  (not
     (String.starts_with ~prefix:"Darklang.Stdlib.Json.__" candidate.body.S.name))
  && (not
        (candidate.isRecursive || candidate.hasClosures
       || candidate.hasTailCalls))
  && (depth < config.I.maxInlineDepth
     || (config.I.maxInlineDepth > 0 && isExternalIdentity candidate))
  && (ordinary || projectedSum config candidate func result siteCount)

let inlineTupleLoop config state block index result args candidate depth count =
  let fn = candidate.body in
  let supported = function
    | AST.TList elem -> EscapeAnalysisFacts.isScalarType elem
    | typ -> EscapeAnalysisFacts.isScalarType typ
  in
  (* A scanner can carry its input string around the loop and return
     scalar positions. The cloned edges remain visible to ownership
     insertion. Keep the existing restrictions on result fields. *)
  let supportedParameter (param : A.typedParam) =
    match param.A.typ with AST.TString -> true | typ -> supported typ
  in
  match fn.S.returnType with
  | AST.TTuple elements
    when state.func.S.id <> fn.S.id
         && depth < config.I.maxInlineDepth
         && (not
               (candidate.hasClosures || candidate.hasTailCalls
              || candidate.origin = External))
         && candidate.size <= config.I.maxProjectedInlineSize
         && count <= config.I.maxProjectedInlineSites
         && candidate.size <= state.copyBudget
         && List.length fn.S.typedParams = List.length args
         && List.for_all supported elements
         && List.for_all supportedParameter fn.S.typedParams -> (
      match tryLoopProjection state.func block index result elements with
      | None -> None
      | Some (parameters, remaining) ->
          Option.map
            (fun (body, returns) ->
              let projection = Some { returns; parameters; remaining } in
              let state =
                { state with copyBudget = state.copyBudget - candidate.size }
              in
              cloneAt state block index result args { candidate with body }
                depth projection)
            (tupleLoop fn elements))
  | _ -> None

let inlineFunction ~inlineTupleLoops (config : I.inliningConfig) candidates
    externals (func : S.functionDef) =
  let useExternal =
    countExternalCalls externals func <= config.I.maxExternalInlineSites
  in
  let counts =
    S.LabelMap.fold
      (fun _ block counts ->
        List.fold_left
          (fun counts (_, operation) ->
            match operation with
            | A.Call (name, _) ->
                FunctionIdMap.add name
                  (addInt 1
                     (Option.value ~default:0
                        (FunctionIdMap.tryFind name counts)))
                  counts
            | _ -> counts)
          counts block.S.operations)
      func.S.blocks FunctionIdMap.empty
  in
  let rec visit state sites previousBlocks =
    let sites =
      if previousBlocks == state.func.S.blocks then sites
      else refreshCallSites state sites
    in
    match S.LabelMap.max_binding_opt sites with
    | None -> state.func
    | Some (label, (block, pending)) -> (
        let index, id, name, args, rest =
          match pending with
          | (index, id, name, args) :: rest -> (index, id, name, args, rest)
          | [] -> Crash.crash "SSA inlining retained an empty site worklist"
        in
        let withPending block = function
          | [] -> S.LabelMap.remove label sites
          | pending -> S.LabelMap.add label (block, pending) sites
        in
        let visitNext next =
          visit next (withPending block rest) state.func.S.blocks
        in
        let visitLinear (next, replacement, pending) =
          visit next (withPending replacement pending) next.func.S.blocks
        in
        let state = { state with processed = Set.add id state.processed } in
        let depth = Option.value ~default:0 (M.find_opt id state.depths) in
        match
          ( FunctionIdMap.tryFind name candidates,
            S.LabelMap.find_opt label state.func.S.blocks )
        with
        | Some candidate, Some block when candidate.isRecursive -> (
            match
              tryExpandBoundedCall config state block index id args candidate
            with
            | Some expanded -> visitNext expanded
            | None when not inlineTupleLoops -> visitNext state
            | None -> (
                let count =
                  Option.value ~default:0 (FunctionIdMap.tryFind name counts)
                in
                match
                  inlineTupleLoop config state block index id args candidate
                    depth count
                with
                | Some next -> visitNext next
                | None -> visitNext state))
        | Some candidate, Some block
          when (candidate.origin <> External
               || useExternal
               || mandatoryExternal candidate)
               && List.length candidate.body.S.typedParams = List.length args
          -> (
            let count =
              Option.value ~default:0 (FunctionIdMap.tryFind name counts)
            in
            match
              tryProjectedPlan config state.func block index id count candidate
            with
            | Some projection -> (
                match
                  cloneLinearAt state block index id args candidate depth
                    (Some projection) rest
                with
                | Some inlined -> visitLinear inlined
                | None ->
                    visitNext
                      (cloneAt state block index id args candidate depth
                         (Some projection)))
            | None
              when shouldInline candidate config depth state.func id count -> (
                match
                  cloneLinearAt state block index id args candidate depth None rest
                with
                | Some inlined -> visitLinear inlined
                | None ->
                    let returns =
                      S.LabelMap.fold
                        (fun _ body count ->
                          match body.S.terminator with
                          | S.Return _ -> addInt count 1
                          | _ -> count)
                        candidate.body.S.blocks 0
                    in
                    let after = List.drop (index + 1) block.S.operations in
                    if
                      returns <= 1
                      || canShareLargeContinuation candidate.body.S.returnType
                      || Option.is_some
                           (continuationRegion state.copyBudget state.func block
                              id after returns)
                    then
                      visitNext
                        (cloneAt state block index id args candidate depth None)
                    else visitNext state)
            | None -> visitNext state)
        | _ -> visitNext state)
  in
  let state = initialState func in
  visit state (refreshCallSites state S.LabelMap.empty) state.func.S.blocks

module FS = SpecializationIdentity.FunctionSet

let directCalls (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block calls ->
      List.fold_left
        (fun calls (_, operation) ->
          match operation with
          | A.Call (target, _) | A.BorrowedCall (target, _) | A.TailCall (target, _) ->
              FS.add target calls
          | _ -> calls)
        calls block.S.operations)
    func.S.blocks FS.empty

let candidate ~origin ~isRecursive source (body : S.functionDef) =
  let size, hasClosures, hasTailCalls =
    S.LabelMap.fold
      (fun _ block facts ->
        List.fold_left
          (fun (size, closures, tails) (_, operation) ->
            let closure, tail =
              match operation with
              | A.ClosureAlloc _ | A.ClosureCall _ -> (true, false)
              | A.ClosureTailCall _ -> (true, true)
              | A.TailCall _ | A.IndirectTailCall _ -> (false, true)
              | _ -> (false, false)
            in
            (addInt size 1, closures || closure, tails || tail))
          facts block.S.operations)
      body.S.blocks (0, false, false)
  in
  { source; body; origin; isRecursive; size; hasClosures; hasTailCalls }

(* Keep this target-dependent operation visible to instruction selection. *)
let trigFma = AST.namedFunctionId "Darklang.Stdlib.Math.__trigFma"

let simpleExternals config functions =
  List.fold_left
    (fun templates (func : S.functionDef) ->
      if func.S.id = trigFma || S.LabelMap.cardinal func.S.blocks <> 1 then templates
      else
        match S.LabelMap.find_opt func.S.entry func.S.blocks with
        | Some { S.terminator = S.Return _; operations; _ }
          when List.length operations <= config.I.maxFunctionSize
               && config.I.maxInlineDepth > 0
               && not (String.starts_with ~prefix:"Darklang.Stdlib.Json.__" func.S.name) ->
            let rawRead = I.isScalarRawReadReturnType func.S.returnType in
            if List.for_all
                 (fun (_, operation) ->
                   if rawRead then I.isScalarRawReadExternalCExpr operation
                   else I.isSimpleExternalCExpr operation)
                 operations
            then FunctionIdMap.add func.S.id func templates
            else templates
        | _ -> templates)
    FunctionIdMap.empty functions

(* Keep multi-block exports closed over existing leaf templates. *)
let externalCandidates config functions =
  let leaves = simpleExternals config functions in
  let eligible (func : S.functionDef) =
    config.I.maxInlineDepth > 0
    && S.LabelMap.cardinal func.S.blocks > 1
    && returnsScalarBoxes func
    && (candidate ~origin:External ~isRecursive:false func func).size
       <= config.I.maxFunctionSize
    && S.LabelMap.for_all
         (fun _ block ->
           List.for_all
             (fun (_, op) ->
               match op with
               | A.RecordAlloc (desc, fields) ->
                   scalarBox func.S.returnType desc fields
               | A.Call (target, _) -> FunctionIdMap.containsKey target leaves
               | _ -> I.isSimpleExternalCExpr op)
             block.S.operations)
         func.S.blocks
  in
  List.fold_left
    (fun map (func : S.functionDef) ->
      if eligible func then FunctionIdMap.add func.S.id func map else map)
    leaves functions

(* A reader instantiated for the program's types can live in the separately
   compiled dependency group. Destructuring also emits reads of wildcard
   fields. Keeping those dead aliases would lose the caller's proof that
   each list moves only once around a loop. *)
let dependencyProjection contracts (fn : S.functionDef) =
  match (fn.S.typedParams, S.LabelMap.find_opt fn.S.entry fn.S.blocks) with
  | ( [ ({ A.typ = AST.TTuple types; _ } as param) ],
      Some
        ({ S.parameters = []; terminator = S.Return (A.Var result); _ } as body)
    )
    when S.LabelMap.cardinal fn.S.blocks = 1
         && fn.S.entryRetained = []
         && fn.S.returnOwnership = A.OwnedReturn
         && not (FunctionIdMap.containsKey fn.S.id contracts) -> (
      let arity = List.length types in
      let rec read aliases fields = function
        | [] -> M.find_opt result fields
        | (id, (A.Atom (A.Var src) | A.TypedAtom (A.Var src, _))) :: rest
          when valueType fn src = valueType fn id ->
            if Set.mem src aliases then read (Set.add id aliases) fields rest
            else
              Option.bind (M.find_opt src fields) (fun index ->
                  read aliases (M.add id index fields) rest)
        | (id, A.TupleGet (A.Var src, index)) :: rest
          when Set.mem src aliases && index >= 0 && index < arity ->
            read aliases (M.add id index fields) rest
        | _ -> None
      in
      match read (Set.singleton param.A.id) M.empty body.S.operations with
      | Some index when List.nth_opt types index = Some fn.S.returnType ->
          let operations = [ (result, A.TupleGet (A.Var param.A.id, index)) ] in
          Some
            {
              fn with
              S.blocks =
                S.LabelMap.singleton fn.S.entry { body with S.operations };
            }
      | _ -> None)
  | _ -> None

let addDependencyProjections config contracts dependencies templates =
  externalCandidates config
    (List.filter_map (dependencyProjection contracts) dependencies)
  |> FunctionIdMap.fold
       (fun known id fn -> FunctionIdMap.add id fn known)
       templates

(* Specialization can expose a call through a forwarding lambda after the
   ordinary inliner has run. Charge blocks, field reads and primitive work
   against the callback budget. Pattern bindings often add several typed
   aliases per field, so cap total growth separately, including aliases. *)
let fitsCallbackPredicate candidate =
  let limit = SSAHigherOrderSpecialization.maxTargetNodes in
  let blocks = candidate.body.S.blocks in
  let blockCount = S.LabelMap.cardinal blocks in
  let rec charge remaining = function
    | _ when remaining < 0 -> None
    | [] -> Some remaining
    | (_, (A.Atom (A.Var _) | A.TypedAtom (A.Var _, _))) :: rest ->
        charge remaining rest
    | (_, (A.Atom _ | A.TypedAtom _ | A.Prim _ | A.UnaryPrim _ | A.IfValue _
          | A.TupleGet _ | A.RecordGet _)) :: rest ->
        charge (remaining - 1) rest
    | _ -> None
  in
  addInt candidate.size blockCount <= 2 * limit
  && Option.is_some
       (S.LabelMap.fold
          (fun _ block budget ->
            Option.bind budget (fun n -> charge n block.S.operations))
          blocks (Some (limit - blockCount)))

let inlineWith ~inlineTupleLoops specializing selected config externals
    excluded localSource functions =
  let source =
    FunctionIdMap.ofList (List.map (fun (f : S.functionDef) -> (f.S.id, f)) localSource)
  in
  let graph =
    FunctionIdMap.ofList (List.map (fun (f : S.functionDef) -> (f.S.id, directCalls f)) localSource)
  in
  let names = FS.of_list (List.map (fun (f : S.functionDef) -> f.S.id) localSource) in
  let recursive =
    List.fold_left
      (fun recursive component ->
        if FS.cardinal component > 1 then FS.union component recursive else recursive)
      (FS.filter (fun id -> exists (FS.mem id) (FunctionIdMap.tryFind id graph)) names)
      (I.findSCCs names graph)
  in
  let candidates =
    FunctionIdMap.fold
      (fun candidates id func ->
        FunctionIdMap.add id
          (candidate ~origin:External ~isRecursive:false func func) candidates)
      FunctionIdMap.empty externals
  in
  let candidates =
    List.fold_left
      (fun candidates (body : S.functionDef) ->
        if body.S.id = trigFma || FS.mem body.S.id excluded then candidates
        else
          match FunctionIdMap.tryFind body.S.id source with
          | Some original when not specializing ->
              FunctionIdMap.add body.S.id
                (candidate ~origin:Local ~isRecursive:(FS.mem body.S.id recursive) original body)
                candidates
          | Some original
            when body.S.returnType = AST.TBool && not (FS.mem body.S.id recursive) ->
              let predicate =
                candidate ~origin:CallbackPredicate ~isRecursive:false original body
              in
              if fitsCallbackPredicate predicate then
                FunctionIdMap.add body.S.id predicate candidates
              else candidates
          | None when specializing ->
              FunctionIdMap.add body.S.id
                (candidate ~origin:Local ~isRecursive:(FS.mem body.S.id (directCalls body)) body body)
                candidates
          | _ -> candidates)
      (if specializing then FunctionIdMap.empty else candidates) functions
  in
  List.map
    (fun (func : S.functionDef) ->
      if selected func.S.id then
        inlineFunction ~inlineTupleLoops config candidates externals func
      else func)
    functions

let inlineProgramWithExternalCandidatesAndExclusions ~inlineTupleLoops config =
  inlineWith ~inlineTupleLoops false (fun _ -> true) config

let inlineGeneratedInto selected config =
  inlineWith ~inlineTupleLoops:false true selected config
