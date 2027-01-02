(* RcSSARefCountInsertion.ml - Insert ownership operations directly in SSA ANF blocks. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module F = RcTypeFacts
module R = RcValueFacts
module Shape = RcShapePlanning
module C = RcCleanup
module P = MemoryPlanning
module L = RcSSAValueLiveness
module Ret = RcSSAReturnAnalysis
module M = F.TempMap
module Set = R.TempSet
module Calls = RcSSAConsumingCalls

type selfTail =
  | Plain
  | RedirectTo of AST.functionId * Set.t
  | OwningEntry of AST.functionId
  | ConsumingEntry of AST.functionId

type definitions = {
  operations : A.cExpr M.t;
  scalarFields : Set.t;
  owned : Set.t;
  ownedParams : Set.t;
  types : AST.semanticType M.t;
  funcReg : TypeRegistries.functionRegistry;
}

let exists predicate = function Some value -> predicate value | None -> false

let named reg target predicate =
  exists (fun (name, _) -> predicate name) (FunctionIdMap.tryFind target reg)

let starts prefix name = String.starts_with ~prefix name

type uniqueSet = { helper : string; unique : string; flagIndex : int }

let uniqueSets =
  [
    {
      helper = "Darklang.Stdlib.Dict.__setHelper";
      unique = "Darklang.Stdlib.Dict.__setHelperUnique";
      flagIndex = 5;
    };
    {
      helper = "Darklang.Stdlib.Dict.__removeHelper";
      unique = "Darklang.Stdlib.Dict.__removeHelperUnique";
      flagIndex = 4;
    };
    {
      helper = "Darklang.Stdlib.List.__setAtHelper";
      unique = "Darklang.Stdlib.List.__setAtUnique";
      flagIndex = 3;
    };
    {
      helper = "Darklang.Stdlib.List.__pushBackHelper";
      unique = "Darklang.Stdlib.List.__pushBackUnique";
      flagIndex = 2;
    };
    (* where the flag's helper was inlined *)
    {
      helper = "Darklang.Stdlib.List.__pushBack";
      unique = "Darklang.Stdlib.List.__pushBackUnique";
      flagIndex = 2;
    };
    {
      helper = "Darklang.Stdlib.List.__vectorPushBack";
      unique = "Darklang.Stdlib.List.__pushBackUnique";
      flagIndex = 2;
    };
    {
      helper = "Darklang.Stdlib.List.__digitsSetAt";
      unique = "Darklang.Stdlib.List.__setAtUnique";
      flagIndex = 3;
    };
  ]

let setHelper reg target =
  match FunctionIdMap.tryFind target reg with
  | Some (name, AST.TFunction (params, _)) ->
      List.find_map
        (fun set ->
          if name = set.helper || starts (set.helper ^ "_") name then
            Some (set, name, params)
          else None)
        uniqueSets
  | _ -> None

let uniqueHelperFor reg set name =
  let helper = set.unique ^
    String.sub name (String.length set.helper)
      (String.length name - String.length set.helper) in
  let id = AST.namedFunctionId helper in
  match FunctionIdMap.tryFind id reg with
  | None -> None
  | Some (actual, _) when actual = helper -> Some id
  | Some (actual, _) -> Crash.crash ("Unique helper " ^ helper ^ " conflicts with " ^ actual)

let uniqueHelperCall reg target args =
  match setHelper reg target with
  | Some (set, _, params)
    when List.length params = set.flagIndex + 1
         && List.length args = set.flagIndex + 1
         && List.nth params set.flagIndex = AST.TBool
         && List.nth args set.flagIndex = A.BoolLiteral false ->
      Some
        (A.Call
           ( target,
             List.mapi
               (fun index arg ->
                 if index = set.flagIndex then A.BoolLiteral true else arg)
               args ))
  (* The flag specialized away, but the registry may still list it. *)
  | Some (set, name, params)
    when List.length params >= set.flagIndex
         && List.length args = set.flagIndex ->
      Option.map
        (fun helper -> A.Call (helper, args))
        (uniqueHelperFor reg set name)
  | _ -> None

let isListUpdate name =
  List.exists
    (fun set ->
      starts "Darklang.Stdlib.List." set.helper
      && (name = set.helper || starts (set.helper ^ "_") name))
    uniqueSets

let contains text part =
  let rec at index =
    index + String.length part <= String.length text
    && (String.sub text index (String.length part) = part || at (index + 1))
  in
  at 0

let isEmptyListCall reg = function
  | A.Call (target, []) ->
      named reg target (starts "Darklang.Stdlib.List.__empty")
  | _ -> false

(* Pattern heads borrow a slot of the matched list. Track that dependency
   like a record projection so returns, captures and joins retain the value
   only when it leaves the source's lifetime. *)
let listHeadSource reg = function
  | A.BorrowedCall (target, [ A.Var source; _ ])
    when named reg target
           (String.equal "Darklang.Stdlib.List.__digitsGetAt_i64") ->
      Some source
  | call -> SSAListPatterns.borrowedHead reg call

let indexOperations (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block acc ->
      List.fold_left
        (fun acc (id, operation) -> M.add id operation acc)
        acc block.S.operations)
    func.S.blocks M.empty

let nonRcDefinition funcReg typ operation =
  Shape.cexprProducesNonRcSentinel operation
  || isEmptyListCall funcReg operation
  ||
  match (operation, typ) with
  | A.Atom (A.IntLiteral (A.Int64 0L)), Some (AST.TList _ | AST.TDict _) -> true
  | _ -> false

let ownedOperation ctx types id operation =
  match M.find_opt id types with
  | None -> false
  | Some typ ->
      let adopts =
        match operation with
        | A.TypedAtom (A.Var source, resultType) -> (
            M.find_opt source types = Some AST.TInternalRawPtr
            && match resultType with AST.TStream _ -> false | _ -> true)
        | _ -> false
      in
      let materializes =
        match operation with
        | A.BorrowedCall _ ->
            Option.is_none (listHeadSource ctx.F.funcReg operation)
        | A.IfValue _ -> true
        | _ -> false
      in
      Shape.bindingNeedsAutomaticDec ctx operation typ
      && ((not (R.isBorrowingExpr operation)) || adopts || materializes)
      && not (nonRcDefinition ctx.F.funcReg (Some typ) operation)

(* An owning entry's self calls name the borrowing entry: `alsoSelf`. *)
let definitions ?(alsoSelf = fun _ -> false) ~ownListWalks ctx frontier
    (func : S.functionDef)
    =
  let types = func.S.freshValueTypes in
  let operations = indexOperations func in
  let ownedOperations =
    M.fold
      (fun id operation owned ->
        if ownedOperation ctx types id operation then Set.add id owned
        else owned)
      operations Set.empty
  in
  let ownedBlocks =
    S.LabelMap.fold
      (fun _ block owned ->
        List.fold_left
          (fun owned (param : A.typedParam) ->
            if
              P.rcShapeNeedsOwnedScopeRelease
                (Shape.outerShapeForType ctx param.A.typ)
            then Set.add param.A.id owned
            else owned)
          owned block.S.parameters)
      func.S.blocks ownedOperations
  in
  let returned = Ret.analyze func in
  let returningSelf =
    M.exists
      (fun id operation ->
        match operation with
        | A.Call (target, _) when target = func.S.id || alsoSelf target ->
            exists (Set.mem id) (M.find_opt id returned.Ret.afterDefinition)
        | _ -> false)
      operations
  in
  let atEntry =
    if returningSelf then
      Option.value ~default:Set.empty
        (S.LabelMap.find_opt func.S.entry returned.Ret.atEntry)
    else Set.empty
  in
  (* Arguments the function passes to itself; an accumulator gets a value
     produced in this call at every one of them. *)
  let selfArguments =
    M.fold
      (fun _ operation found ->
        match operation with
        | A.Call (target, args) when target = func.S.id || alsoSelf target ->
            args :: found
        | _ -> found)
      operations []
  in
  (* A value this call produced, possibly reached through copies; an inlined
     `+` may have no recorded type here. *)
  let rec fresh value =
    Set.mem value ownedOperations
    ||
    match M.find_opt value operations with
    | Some (A.Atom (A.Var source)) -> fresh source
    | Some (A.StringConcat _) -> true
    | _ -> false
  in
  let accumulates index =
    selfArguments <> []
    && List.for_all
         (fun args ->
           match List.nth_opt args index with
           | Some (A.Var value) -> fresh value
           | _ -> false)
         selfArguments
  in
  let rec root value =
    match M.find_opt value operations with
    | Some (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _)) -> root source
    | _ -> value
  in
  (* A list the loop sets an element of, handed on changed or unchanged:
     owning it lets the set update it in place. *)
  let setsInto (param : A.typedParam) =
    M.exists
      (fun _ operation ->
        match operation with
        | A.Call (target, A.Var list :: _) ->
            root list = param.A.id && named ctx.F.funcReg target isListUpdate
        | _ -> false)
      operations
  in
  let updatedList index (param : A.typedParam) =
    let empty value =
      match M.find_opt value operations with
      | Some (A.Atom (A.IntLiteral (A.Int64 0L))) -> true
      | _ -> false
    in
    (* an empty list (a fallback when the set fails) counts as made here *)
    let passed args =
      match List.nth_opt args index with
      | Some (A.Var value) when empty (root value) -> Some param.A.id
      | Some (A.Var value) -> Some (root value)
      | Some (A.IntLiteral (A.Int64 0L)) -> Some param.A.id
      | _ -> None
    in
    match param.A.typ with
    | AST.TList _ ->
        setsInto param
        && List.exists
             (fun args ->
               exists
                 (fun value -> value <> param.A.id && Set.mem value ownedOperations)
                 (passed args))
             selfArguments
        && List.for_all
             (fun args ->
               exists
                 (fun value -> value = param.A.id || Set.mem value ownedOperations)
                 (passed args))
             selfArguments
    | _ -> false
  in
  (* Retain the incoming list once and transfer each new tail to the next
     iteration. The loop-wide ownership check below also requires every other
     managed argument to transfer or stay borrowed across the backedge. *)
  let traversesList index (param : A.typedParam) =
    match param.A.typ with
    | AST.TList elem when EscapeAnalysisFacts.isScalarType elem ->
        selfArguments <> []
        && M.for_all
             (fun id operation ->
               match operation with
               | A.Call (target, _) when target = func.S.id || alsoSelf target ->
                   exists (Set.mem id) (M.find_opt id returned.Ret.afterDefinition)
               | _ -> true)
             operations
        && List.for_all
             (fun args ->
               match List.nth_opt args index with
               | Some (A.Var value) -> (
                   match M.find_opt (root value) operations with
                   | Some (A.Call (target, [ A.Var source ])) ->
                       root source = param.A.id
                       && named ctx.F.funcReg target
                            (String.equal "Darklang.Stdlib.List.__tail_i64")
                   | _ -> false)
               | _ -> false)
             selfArguments
    | _ -> false
  in
  let accumulator index (param : A.typedParam) =
    returningSelf
    && ((accumulates index
        &&
        match param.A.typ with
        | AST.TString | AST.TList _ | AST.TDict _ -> true
        | _ -> false)
       || updatedList index param
       || (ownListWalks && traversesList index param))
  in
  (* Loop state and returned records or tuples are owned on their own. *)
  let ownedState (param : A.typedParam) =
    Set.mem param.A.id frontier
    || Set.mem param.A.id atEntry
       && match param.A.typ with
          | AST.TRecord _ | AST.TTuple _ -> true
          | _ -> contains func.S.name "$trmo"
  in
  (* Any other managed argument must be the parameter itself, unchanged, or
     its release after the call would keep the call from becoming a loop. *)
  let passedThrough index (param : A.typedParam) =
    List.for_all
      (fun args ->
        match List.nth_opt args index with
        | Some (A.Var value) -> value = param.A.id
        | Some _ -> true
        | None -> false)
      selfArguments
  in
  (* Owning accumulators only pays when the self call becomes a loop, which
     needs every value it releases afterwards owned too. *)
  let ownsAccumulators =
    List.exists Fun.id (List.mapi accumulator func.S.typedParams)
    && List.for_all Fun.id
         (List.mapi
            (fun index (param : A.typedParam) ->
              accumulator index param || ownedState param
              || passedThrough index param
              || not
                   (P.rcShapeNeedsOwnedScopeRelease
                      (Shape.outerShapeForType ctx param.A.typ)))
            func.S.typedParams)
  in
  let ownedParams =
    Set.of_list
      (List.filter_map Fun.id
         (List.mapi
            (fun index (param : A.typedParam) ->
              if
                (ownedState param
                (* A self-recursive loop owns the values it replaces each
                   iteration, so the next iteration can release the old ones. *)
                || (ownsAccumulators && accumulator index param))
                && P.rcShapeNeedsOwnedScopeRelease
                     (Shape.outerShapeForType ctx param.A.typ)
              then Some param.A.id
              else None)
            func.S.typedParams))
  in
  (* A typed scalar field is a copy. Do not extend the parent's lifetime
     through later uses of that copy. Erased sum payloads and raw loads can
     carry pointers even when their temporary looks like an integer. *)
  let scalarFields =
    M.fold
      (fun id operation fields ->
        match F.fixedField types operation with
        | Some (source, typ)
          when EscapeAnalysisFacts.isScalarType typ
               && M.find_opt id types = Some typ
               && exists
                    (Calls.projectionOwnerType ctx)
                    (M.find_opt source types) ->
            Set.add id fields
        | _ -> fields)
      operations Set.empty
  in
  {
    operations;
    scalarFields;
    owned = Set.union ownedBlocks ownedParams;
    ownedParams;
    types;
    funcReg = ctx.F.funcReg;
  }

let sourceOfAlias = R.tryOwnershipPreservingAliasSource

(*
   Pattern lowering reuses scalar getAt wrappers for erased payload types.
   Their result can still point into the source list after the call returns.
*)
let borrowedSource funcReg = function
  | A.BorrowedCall _ as call -> listHeadSource funcReg call
  | A.Call (target, A.Var source :: _)
    when named funcReg target (fun name ->
             starts "Darklang.Stdlib.List.__getAt" name
             || starts "Builtin.listGetAt" name) ->
      Some source
  | A.Prim ((A.BitAnd | A.BitOr), A.Var source, _)
  | A.TupleGet (A.Var source, _)
  | A.RecordGet (_, A.Var source, _)
  | A.RawGet (A.Var source, _, _)
  | A.RawTake (A.Var source, _, _)
  | A.StringToRawPtr (A.Var source)
  | A.BlobToRawPtr (A.Var source)
  | A.DictToRawPtr (A.Var source)
  | A.ListToRawPtr (A.Var source)
  | A.FixedBlockToRawPtr (A.Var source) ->
      Some source
  | _ -> None

let ownerOf definitions id =
  let rec follow visited id =
    if Set.mem id visited then None
    else if Set.mem id definitions.owned then Some id
    else
      Option.bind
        (Option.bind (M.find_opt id definitions.operations) sourceOfAlias)
        (follow (Set.add id visited))
  in
  follow Set.empty id

(* The owned value [id] aliases or was projected out of. *)
let projectionOwner definitions id =
  let rec follow visited id =
    if Set.mem id visited then None
    else if Set.mem id definitions.owned then Some id
    else
      Option.bind (M.find_opt id definitions.operations) (fun operation ->
          match sourceOfAlias operation with
          | Some source -> follow (Set.add id visited) source
          | None ->
              Option.bind
                (borrowedSource definitions.funcReg operation)
                (follow (Set.add id visited)))
  in
  follow Set.empty id

let isNonRcSentinel definitions id =
  let rec follow visited id =
    if Set.mem id visited then false
    else
      match M.find_opt id definitions.operations with
      | Some operation
        when nonRcDefinition definitions.funcReg
               (M.find_opt id definitions.types)
               operation ->
          true
      | Some operation ->
          exists (follow (Set.add id visited)) (sourceOfAlias operation)
      | None -> false
  in
  follow Set.empty id

let returnedCall (block : S.block) =
  match block.S.terminator with
  | S.Return (A.Var returned) -> (
      match
        List.fold_left
          (fun _ operation -> Some operation)
          None block.S.operations
      with
      | Some (id, A.Call (target, args)) when id = returned ->
          Some (id, target, args)
      | _ -> None)
  | _ -> None

let incomingArguments (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block incoming ->
      match block.S.terminator with
      | S.Jump (label, args) -> (
          match S.LabelMap.find_opt label func.S.blocks with
          | None -> Crash.crash "SSA loop state: missing jump target"
          | Some target ->
              if List.length target.S.parameters <> List.length args then
                Crash.crash "SSA loop state: mismatched jump arguments";
              List.fold_left2
                (fun incoming (param : A.typedParam) arg ->
                  M.update param.A.id
                    (fun args -> Some (arg :: Option.value ~default:[] args))
                    incoming)
                incoming target.S.parameters args)
      | S.Return _ | S.Branch _ -> incoming)
    func.S.blocks M.empty

(* An inlined helper may permute its inputs on a backedge, e.g.
   x = phi(xs, y), y = phi(ys, x). Each block argument already carries
   one reference. Let the outer loop adopt those references on its own
   backedge instead of releasing them after a recursive call.

   First reach forward from function inputs and owned call results, such
   as x' = replace(x, i). Then remove values with any unsupported
   predecessor, including the outer backedges.
   This rejects both a cycle with no source and a join that hides a borrow. *)
let forwardedListParams ctx (func : S.functionDef) operations incoming candidates =
  let inputs =
    List.fold_left
      (fun inputs ((param : A.typedParam), args) ->
        if Calls.scalarList func param.A.id then M.add param.A.id args inputs
        else inputs)
      M.empty candidates
  in
  if
    M.is_empty inputs || M.is_empty incoming
    || not (EscapeAnalysisFacts.isScalarType func.S.returnType)
  then Set.empty
  else
    let types = func.S.freshValueTypes in
    let rec root id =
      match M.find_opt id operations with
      | Some (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
        when M.find_opt id types = M.find_opt source types ->
          root source
      | _ -> id
    in
    let throughBlock = function
      | A.Var id -> M.mem (root id) incoming
      | _ -> false
    in
    let inputs = M.filter (fun _ args -> List.exists throughBlock args) inputs in
    if M.is_empty inputs then Set.empty
    else
      let transferable = Calls.transferable ctx func in
      (* A call that produces an owned list supplies a new unit even if it
         returned the same storage. Borrowed projections do not. *)
      let produced id =
        Set.mem id transferable
        &&
        match M.find_opt id operations with
        | Some (A.Call _ as op) -> ownedOperation ctx types id op
        | _ -> false
      in
      let forwards values id = function
        | A.Var source ->
            let origin = root source in
            M.find_opt id types = M.find_opt source types
            && (Set.mem origin values || produced origin)
        | _ -> false
      in
      let rec settle step values =
        let next = step values in
        if Set.equal values next then values else settle step next
      in
      let roots = M.fold (fun id _ set -> Set.add id set) inputs Set.empty in
      let reach values =
        M.fold
          (fun id args values ->
            if List.exists (forwards values id) args then Set.add id values
            else values)
          incoming values
      in
      let sources = M.fold M.add inputs incoming in
      let prune values =
        Set.filter
          (fun id ->
            Set.mem id transferable
            && exists (List.for_all (forwards values id)) (M.find_opt id sources))
          values
      in
      Set.inter roots (settle prune (settle reach roots))

(* An ordinary entry can own replaceable state when every backedge can
   transfer it. An owning entry can also retain a projection of dying state.
   Analyze each specialized body, including every incoming argument at a join. *)
let loopStateParams ctx (func : S.functionDef) =
  let candidates =
    List.filter_map
      (fun (index, (param : A.typedParam)) ->
        match param.A.typ with
        | (AST.TDict _ | AST.TTuple _ | AST.TRecord _ | AST.TSum _ | AST.TList _)
          when param.A.typ <> func.S.returnType
               && P.rcShapeNeedsOwnedScopeRelease
                    (Shape.outerShapeForType ctx param.A.typ) ->
            Some (index, param)
        | _ -> None)
      (List.mapi (fun index param -> (index, param)) func.S.typedParams)
  in
  if candidates = [] || not (SSATailCallDetection.isEligibleFunctionName func.S.name)
  then (Set.empty, Set.empty)
  else
    let calls =
      S.LabelMap.fold
        (fun _ block calls ->
          match returnedCall block with
          | Some (_, target, args) when target = func.S.id -> args :: calls
          | _ -> calls)
        func.S.blocks []
    in
    if calls = [] then (Set.empty, Set.empty)
    else
      let types = func.S.freshValueTypes in
      let ctx = F.withTempTypes ctx types in
      let operations = indexOperations func in
      let incoming = incomingArguments func in
      let returned =
        S.LabelMap.find_opt func.S.entry (Ret.analyze func).Ret.atEntry
      in
      let locallyOwned id =
        exists (ownedOperation ctx types id) (M.find_opt id operations)
      in
      let rec allOrigins predicate visited = function
        | A.Var id as value -> (
            if Set.mem id visited then false
            else
              let visited = Set.add id visited in
              let follow = allOrigins predicate visited in
              match M.find_opt id incoming with
              | Some args -> List.for_all follow args
              | None -> (
                  match
                    Option.bind (M.find_opt id operations) sourceOfAlias
                  with
                  | Some source when not (locallyOwned id) ->
                      follow (A.Var source)
                  | _ -> predicate visited value))
        | value -> predicate visited value
      in
      let candidates =
        List.filter_map
          (fun (index, (param : A.typedParam)) ->
            let args =
              List.map
                (fun args ->
                  match List.nth_opt args index with
                  | Some arg -> arg
                  | None ->
                      Crash.crash "SSA loop state: missing self call argument")
                calls
            in
            if
              exists (Set.mem param.A.id) returned
              || List.for_all
                   (allOrigins
                      (fun _ value -> value = A.Var param.A.id)
                      Set.empty)
                   args
            then None
            else Some (param, args))
          candidates
      in
      let transferable owned _ = function
        | A.Var id ->
            Set.mem id owned || locallyOwned id
            || exists
                 (nonRcDefinition ctx.F.funcReg (M.find_opt id types))
                 (M.find_opt id operations)
        | _ -> true
      in
      let rec ownedSource owned visited = function
        | A.Var id ->
            locallyOwned id || Set.mem id owned
            || exists
                 (fun source ->
                   allOrigins (ownedSource owned) visited (A.Var source))
                 (Option.bind (M.find_opt id operations)
                    (borrowedSource ctx.F.funcReg))
        | _ -> false
      in
      (* Retaining several list fields of a returned aggregate pays for each
         list where the borrowing loop releases the aggregate once. Require a
         visible allocation to specialize multiple projected list parameters. *)
      let listCandidates =
        List.fold_left
          (fun count ((param : A.typedParam), _) ->
            match param.A.typ with AST.TList _ -> count + 1 | _ -> count)
          0 candidates
      in
      let freshListParent _ = function
        | A.Var id ->
            locallyOwned id
            && (listCandidates = 1
               || exists
                    (function
                      | A.TupleAlloc _ | A.RecordAlloc _ | A.RecordClone _ -> true
                      | _ -> false)
                    (M.find_opt id operations))
        | _ -> false
      in
      let projectsFresh owned ~fieldsOnly visited = function
        | A.Var id when not (locallyOwned id) ->
            exists
              (fun operation ->
                let source =
                  if fieldsOnly then
                    match operation with
                    | A.TupleGet (A.Var source, _)
                    | A.RecordGet (_, A.Var source, _) ->
                        Some source
                    | _ -> None
                  else borrowedSource ctx.F.funcReg operation
                in
                exists
                  (fun source ->
                    let fromOwner =
                      if fieldsOnly then freshListParent else ownedSource owned
                    in
                    allOrigins fromOwner visited (A.Var source))
                  source)
              (M.find_opt id operations)
        | _ -> false
      in
      let settle qualifies =
        let rec validate owned =
          let next =
            Set.of_list
              (List.filter_map
                 (fun ((param : A.typedParam), args) ->
                   if
                     Set.mem param.A.id owned
                     && qualifies owned param.A.typ args
                   then Some param.A.id
                   else None)
                 candidates)
          in
          if Set.equal next owned then owned else validate next
        in
        validate
          (Set.of_list
             (List.map
                (fun ((param : A.typedParam), _) -> param.A.id)
                candidates))
      in
      let canTransfer owned args =
        List.for_all (allOrigins (transferable owned) Set.empty) args
      in
      let ordinary =
        settle (fun owned typ args ->
            match typ with AST.TList _ -> false | _ -> canTransfer owned args)
      in
      let owning =
        settle (fun owned typ args ->
            let fieldsOnly =
              match typ with AST.TList _ -> true | _ -> false
            in
            ((not fieldsOnly) && canTransfer owned args)
            || List.exists
                 (allOrigins (projectsFresh owned ~fieldsOnly) Set.empty)
                 args)
      in
      let forwarded =
        forwardedListParams ctx func operations incoming candidates
      in
      let ordinary = Set.union ordinary forwarded in
      let owning = Set.union owning forwarded in
      (ordinary, if Set.subset owning ordinary then Set.empty else owning)

(* Live values often share a source, so each source is walked once. *)
let liveOwners definitions live =
  let rec roots ((visited, owners) as state) id =
    if Set.mem id visited || Set.mem id definitions.scalarFields then state
    else
      let visited = Set.add id visited in
      let owners =
        Option.fold ~none:owners
          ~some:(fun owner -> Set.add owner owners)
          (ownerOf definitions id)
      in
      let source =
        Option.bind (M.find_opt id definitions.operations) (fun operation ->
            match borrowedSource definitions.funcReg operation with
            | Some _ as source -> source
            | None -> sourceOfAlias operation)
      in
      Option.fold ~none:(visited, owners) ~some:(roots (visited, owners)) source
  in
  snd (Set.fold (fun id state -> roots state id) live (Set.empty, Set.empty))

(* The update helper may drop the displaced slot before it stores the
   replacement. A last use of the container cannot authorize that write
   while another argument is still borrowing from the container. *)
let uniqueSetCall ctx definitions target args =
  match (uniqueHelperCall definitions.funcReg target args, args) with
  | (Some _ as update), A.Var source :: rest -> (
      match ownerOf definitions source with
          | Some owner
        when not
               (named definitions.funcReg target
                  (starts "Darklang.Stdlib.Dict.__removeHelper"))
             || exists (Calls.eligibleCollection ctx) (M.find_opt owner definitions.types) ->
          let otherUses = List.fold_right ANFEffects.addAtomUse rest Set.empty in
          if Set.mem owner (liveOwners definitions otherUses) then None
          else update
      | _ -> None)
  | _ -> None

let valueType definitions kind id =
  match M.find_opt id definitions.types with
  | Some typ -> typ
  | None ->
      let (A.TempId index) = id in
      Crash.crash
        ("SSA RC: " ^ kind ^ " value TempId " ^ string_of_int index
       ^ " has no type")

let release ctx definitions id next =
  let typ = valueType definitions "owned" id in
  let shape = Shape.rcShapeForType ctx typ in
  let _, _, _, kind, metadata, nullable =
    C.createReturnDec ctx id typ shape None
  in
  let operation = C.releaseExprForShape id typ shape kind metadata nullable in
  let dummy, next = A.freshVar next in
  ((dummy, operation), next, (dummy, AST.TUnit))

let retain ctx definitions id next =
  let typ = valueType definitions "retained" id in
  let shape = Shape.rcShapeForType ctx typ in
  let operation = C.retainExprForShape ctx id typ shape in
  let dummy, next = A.freshVar next in
  ((dummy, operation), next, (dummy, AST.TUnit))

let maxValueId (func : S.functionDef) =
  let largest found (A.TempId id) = max found id in
  let parameters found (params : A.typedParam list) =
    List.fold_left (fun found (param : A.typedParam) -> largest found param.A.id)
      found params
  in
  S.LabelMap.fold
    (fun _ block found ->
      List.fold_left
        (fun found (id, _) -> largest found id)
        (parameters found block.S.parameters)
        block.S.operations)
    func.S.blocks
    (parameters (-1) func.S.typedParams)

let releaseSource = function
  | A.RefCountDec (A.Var id, _, _, _)
  | A.RefCountDecString (A.Var id)
  | A.RefCountDecBlob (A.Var id)
  | A.RefCountDecInt (A.Var id) ->
      Some id
  | _ -> None

let capturedValues definitions = function
  | A.TupleAlloc values
  | A.RecordAlloc (_, values)
  | A.ClosureAlloc (_, values)
  | A.RecordClone (_, _, values)
  | A.RecordReuse (_, _, _, values) ->
      values
  | (A.Call (target, [ _; value ]) | A.TailCall (target, [ _; value ]))
    when named definitions.funcReg target (fun name ->
             starts "Darklang.Stdlib.List.__push_i64" name
             || starts "Darklang.Stdlib.List.__pushBack_i64" name) ->
      [ value ]
  | _ -> []

let getLive id table = Option.value ~default:Set.empty (M.find_opt id table)

let getBlockLive label table =
  Option.value ~default:Set.empty (S.LabelMap.find_opt label table)

let descending owners =
  List.sort
    (fun (A.TempId left) (A.TempId right) -> Int.compare right left)
    (Set.elements owners)

(*
   Insert retains and releases using SSA value liveness and edge ownership.
   A live cleanup after a recursive call prevents tail-call
   conversion. In that case the callee retains its arguments,
   so the caller must release its own frontier values.
   Source lifetime continues through the block's remaining
   effects. Finalizers and reference-count inspection can
   observe whether cleanup precedes those effects.
   The successor owns a retained borrowed projection.
   Its aggregate source no longer needs to survive the edge.
*)
let ownedParams ?(ownListWalks = false) ctx frontier (func : S.functionDef) =
  (definitions ~ownListWalks
     (F.withTempTypes ctx func.S.freshValueTypes)
     frontier func)
    .ownedParams

(* Compute every argument against the same pre-call state. One occurrence
   can move a dying unit. Repeated, still-live and borrowed arguments each
   need a separate retain. An empty list literal has no unit to transfer.
   It can start a consuming loop without a borrowing iteration first. *)
let transferCall ctx definitions transferable movable needed transferred args
    (callee : Calls.target) =
  (* A borrowed replacement may point into the very list being updated, or
     into the checked wrapper we would otherwise release before this call.
     Resolve all lenders before deciding whether any argument can move. *)
  let modes = callee.Calls.signature.OwnedIR.parameters in
  let borrowed =
    List.fold_left2
      (fun ids mode arg ->
        match mode with
        | OwnedIR.BorrowedCallParameter -> ANFEffects.addAtomUse arg ids
        | _ -> ids)
      Set.empty modes args
  in
  let needed = Set.union needed (liveOwners definitions borrowed) in
  let take state mode arg =
    Option.bind state (fun (moved, copies) ->
        match (mode, arg) with
        | OwnedIR.UnmanagedCallParameter, _
        | OwnedIR.BorrowedCallParameter, _
        | OwnedIR.ConsumedCallParameter, A.IntLiteral (A.Int64 0L) ->
            Some (moved, copies)
        | OwnedIR.ConsumedCallParameter, A.Var source
          when Set.mem source transferable
               && not (isNonRcSentinel definitions source) -> (
            match ownerOf definitions source with
            | Some owner
              when Set.mem owner movable
                   && not
                        (Set.mem owner needed || Set.mem owner transferred
                       || Set.mem owner moved) ->
                Some (Set.add owner moved, copies)
            | _ -> Some (moved, source :: copies))
        | _ -> None)
  in
  match List.fold_left2 take (Some (Set.empty, [])) modes args with
  | None -> None
  | Some (moved, copies) ->
      (* Inlining can expose a list borrowed from the checked result instead
         of a helper's owned return. Promote all such arguments before
         releasing a dying wrapper. An outstanding borrow keeps the wrapper
         live, and a shared wrapper still owns its field at runtime. *)
      let early =
        List.fold_left
          (fun early source ->
            match projectionOwner definitions source with
            | Some owner
              when (not (Set.mem owner needed || Set.mem owner transferred))
                   && (not (Set.mem owner moved))
                   && exists
                        (fun typ ->
                          Calls.checkedListResult ctx typ
                          || Set.mem owner transferable
                             && Calls.projectionOwnerType ctx typ)
                        (M.find_opt owner definitions.types) ->
                Set.add owner early
            | _ -> early)
          Set.empty copies
      in
      if copies <> [] && Set.is_empty moved && Set.is_empty early then None
      else
        Some (A.Call (callee.Calls.worker, args), List.rev copies, moved, early)

(* In a terminal output block keep drops together after the final list
   computation. Inserting a release between the scalar result and its
   formatting call forces a register save. Never defer across a branch or
   another collection producer. *)
let outputCleanup definitions (block : S.block) =
  let rec terminal = function
    | (_, (A.Atom _ | A.TypedAtom _)) :: rest -> terminal rest
    | (_, A.StdoutWrite _) :: _ -> true
    | _ -> false
  in
  let rec suffix ids = function
    | [] -> ids
    | (id, op) :: rest ->
        let ids = Set.add id ids in
        if
          Set.mem id definitions.owned
          && Option.is_none (sourceOfAlias op)
          && M.find_opt id definitions.types <> Some AST.TString
        then ids
        else suffix ids rest
  in
  match block.S.terminator with
  | S.Return _ ->
      let reversed = List.rev block.S.operations in
      if terminal reversed then suffix Set.empty reversed else Set.empty
  | _ -> Set.empty

let insertBlockLocalOperations ~ownListWalks ~targets ctx frontier selfTail
    (func : S.functionDef) =
  let alsoSelf target =
    match selfTail with
    | OwningEntry borrowing | ConsumingEntry borrowing -> target = borrowing
    | _ -> false
  in
  let definitions =
    definitions ~alsoSelf ~ownListWalks
      (F.withTempTypes ctx func.S.freshValueTypes)
      frontier func
  in
  (* A split loop can move a constructor result to a private entry without a
     consuming-call contract. Keep that state on the existing path, but
     allow helpers to consume unrelated blocks inside the loop. *)
  let transferable =
    let values = Calls.transferable ctx func in
    let excludeState owned =
      let state =
        List.filter_map
          (fun (param : A.typedParam) ->
            match param.A.typ with
            | (AST.TRecord _ | AST.TSum _) as typ when Set.mem param.A.id owned
              ->
                Some typ
            | _ -> None)
          func.S.typedParams
      in
      if state = [] then values
      else
        Set.filter
          (fun id ->
            not
              (exists (fun typ -> List.mem typ state)
                 (M.find_opt id definitions.types)))
          values
    in
    match selfTail with
    | Plain | ConsumingEntry _ -> values
    | RedirectTo (_, owned) -> excludeState owned
    | OwningEntry _ -> excludeState definitions.ownedParams
  in
  let collections =
    Set.filter
      (fun id ->
        exists (Calls.eligibleCollection ctx) (M.find_opt id definitions.types))
      transferable
  in
  let movable =
    if FunctionIdMap.isEmpty targets then Set.empty
    else
      (* Retains on ordinary recursive parameters are paired with cleanup
         by tail-call detection. Only the consuming entry can move an input
         directly. Both entries can move a newly produced accumulator. *)
      let available =
        match selfTail with
        | ConsumingEntry _ -> definitions.owned
        | _ -> Set.diff definitions.owned definitions.ownedParams
      in
      Set.inter available transferable
  in
  (* A consuming entry can move a loop parameter into a separate
     update helper. The ordinary entry must keep that parameter for its
     own cleanup, even after the initial shared iteration. *)
  let canMoveIntoHelper =
    FunctionIdMap.containsKey func.S.id targets
    && M.exists
         (fun _ -> function
           | A.Call (target, _) ->
               target <> func.S.id && FunctionIdMap.containsKey target targets
           | _ -> false)
         definitions.operations
  in
  (* Otherwise keep a self backedge when this loop already owns every
     changing list. Switching entries would retain unchanged inputs
     and run another prologue. A borrowed replacement (for example a field
     of a dying result) can still benefit from the consuming entry. *)
  let localLoop args =
    (not canMoveIntoHelper)
    && List.for_all2
         (fun (param : A.typedParam) arg ->
           (not
              (Calls.listType ctx param.A.typ
              || Calls.projectionOwnerType ctx param.A.typ))
           || arg = A.Var param.A.id
           || Set.mem param.A.id definitions.ownedParams
              &&
              match arg with
              | A.Var src -> Option.is_some (ownerOf definitions src)
              | _ -> false)
         func.S.typedParams args
  in
  let liveness = L.analyze ~owned:definitions.owned func in
  let returned = Ret.analyze func in
  let direct =
    M.fold
      (fun id _ ids ->
        if Set.mem id (getLive id returned.Ret.afterDefinition) then
          Set.add id ids
        else ids)
      definitions.operations Set.empty
  in
  let rec includeCaptured ids =
    let next =
      M.fold
        (fun id operation known ->
          if Set.mem id ids then
            List.fold_left
              (fun ids -> function
                | A.Var source -> Set.add source ids | _ -> ids)
              known
              (capturedValues definitions operation)
          else known)
        definitions.operations ids
    in
    if Set.equal next ids then ids else includeCaptured next
  in
  let returningConstruction = includeCaptured direct in
  let selfRecursive =
    S.LabelMap.exists
      (fun _ block ->
        List.exists
          (fun (_, operation) ->
            match operation with
            | A.Call (target, _) -> target = func.S.id || alsoSelf target
            | _ -> false)
          block.S.operations)
      func.S.blocks
  in
  let dictionaryOwnsChildren id =
    let managed typ =
      P.rcShapeNeedsOwnedScopeRelease (Shape.outerShapeForType ctx typ)
    in
    match M.find_opt id definitions.types with
    | Some (AST.TDict (key, value)) -> managed key || managed value
    | _ -> false
  in
  (* Keep unrelated block cleanup grouped when a collection can release
     children, but end borrows promptly when an update can reuse storage. *)
  let releaseEarly =
    if selfRecursive || Set.is_empty collections
       || M.exists
         (fun _ -> function
           | A.Call (target, _) ->
               FunctionIdMap.containsKey target targets
               || named ctx.F.funcReg target isListUpdate
           | _ -> false)
         definitions.operations
    then collections
    else
      Set.filter
        (fun id ->
          match M.find_opt id definitions.types with
          | Some (AST.TList elem) -> EscapeAnalysisFacts.isScalarType elem
          | _ -> not (dictionaryOwnsChildren id))
        collections
  in
  let initial =
    A.VarGen
      (max 4000 (Int32.to_int (Int32.add (Int32.of_int (maxValueId func)) 1l)))
  in
  let appendRelease (operations, next, types) owner =
    let binding, next, (id, typ) = release ctx definitions owner next in
    (operations @ [ binding ], next, M.add id typ types)
  in
  let blocks, next, types =
    S.LabelMap.fold
      (fun label block (blocks, next, types) ->
        let tailCall = returnedCall block in
        let output = outputCleanup definitions block in
        let operations, next, types, deferred =
          List.fold_left
            (fun (operations, next, types, deferred)
                 ((id, originalOperation) as original) ->
              let needed =
                liveOwners definitions (getLive id liveness.L.afterDefinition)
              in
              let captures = capturedValues definitions originalOperation in
              let returning = Set.mem id returningConstruction in
              let captureRetains, transferred =
                List.fold_left
                  (fun (retains, transferred) -> function
                    | A.Var source when not (isNonRcSentinel definitions source)
                      -> (
                        match M.find_opt source definitions.types with
                        | Some typ
                          when P.rcShapeNeedsBorrowedRetain
                                 (Shape.outerShapeForType ctx typ) -> (
                            match ownerOf definitions source with
                            | Some owner
                              when returning
                                   && (not (Set.mem owner needed))
                                   && not (Set.mem owner transferred) ->
                                (retains, Set.add owner transferred)
                            | _ -> (source :: retains, transferred))
                        | _ -> (retains, transferred))
                    | _ -> (retains, transferred))
                  ([], Set.empty) captures
              in
              let captureBindings, next, types =
                List.fold_left
                  (fun (bindings, next, types) source ->
                    let binding, next, (id, typ) =
                      retain ctx definitions source next
                    in
                    (binding :: bindings, next, M.add id typ types))
                  ([], next, types) (List.rev captureRetains)
              in
              let captureBindings = List.rev captureBindings in
              let reuseBindings, next, types =
                match originalOperation with
                | A.RecordReuse (descriptor, _, A.Var source, _) ->
                    List.fold_left
                      (fun (bindings, next, types) (index, typ) ->
                        let field, next = A.freshVar next in
                        let releaseId, next = A.freshVar next in
                        let shape = Shape.rcShapeForType ctx typ in
                        let _, _, _, kind, metadata, nullable =
                          C.createReturnDec ctx field typ shape None
                        in
                        let release =
                          C.releaseExprForShape field typ shape kind metadata
                            nullable
                        in
                        ( bindings
                          @ [
                              ( field,
                                A.RecordGet (descriptor, A.Var source, index) );
                              (releaseId, release);
                            ],
                          next,
                          M.add releaseId AST.TUnit (M.add field typ types) ))
                      ([], next, types)
                      (List.filter
                         (fun (_, typ) ->
                           P.rcShapeNeedsOwnedScopeRelease
                             (Shape.outerShapeForType ctx typ))
                         (List.mapi
                            (fun index (_, typ) -> (index, typ))
                            descriptor.A.fields))
                | A.RecordReuse _ ->
                    Crash.crash "SSA RC: record reuse source must be a variable"
                | _ -> ([], next, types)
              in
              let operation =
                match originalOperation with
                | A.RawSlotInit (ptr, offset, A.Var source, typ)
                  when (match typ with AST.TStream _ -> false | _ -> true)
                       && exists
                            (fun owner -> not (Set.mem owner needed))
                            (ownerOf definitions source) ->
                    A.RawWriteWord (ptr, offset, A.Var source)
                | _ -> originalOperation
              in
              let rawTransfer =
                match (original, operation) with
                | (_, A.RawSlotInit (_, _, A.Var source, _)), A.RawWriteWord _
                  ->
                    Option.fold ~none:Set.empty ~some:Set.singleton
                      (ownerOf definitions source)
                | _ -> Set.empty
              in
              (* A produced collection may escape through a callback or raw slot.
                 Keep that call on the ordinary ABI when the result falls
                 outside the verified transfer domain. *)
              let directTransfer =
                match operation with
                | A.Call (target, args)
                  when target = func.S.id
                       && exists
                            (fun (returned, _, _) -> returned = id)
                            tailCall
                       && localLoop args ->
                    None
                | A.Call (target, args)
                  when Set.mem id transferable
                       || not
                            (exists (Calls.eligibleTransfer ctx)
                               (M.find_opt id definitions.types)) ->
                    Option.bind
                      (FunctionIdMap.tryFind target targets)
                      (transferCall ctx definitions transferable movable needed
                         transferred args)
                | _ -> None
              in
              let used =
                liveOwners definitions (ANFEffects.cexprTempUses operation)
              in
              (* A self tail call that hands on a value read out of one dying
                 here jumps to the owning entry instead: owned arguments move
                 over, borrowed ones are retained and what they were read out
                 of is released before the jump. In the owning entry the same
                 holds for every self tail call; one that cannot jump calls
                 the borrowing entry. *)
              let ownedJump =
                let candidate =
                  match (selfTail, tailCall) with
                  | RedirectTo (owning, loopState), Some (returned, target, args)
                    when target = func.S.id && returned = id ->
                      Some (owning, loopState, args, true)
                  | OwningEntry borrowing, Some (returned, target, args)
                    when target = borrowing && returned = id ->
                      Some (func.S.id, definitions.ownedParams, args, false)
                  | _ -> None
                in
                Option.bind candidate (fun (target, loopState, args, onlyNeeded) ->
                    let pairs = List.combine func.S.typedParams args in
                    let inState (param : A.typedParam) =
                      Set.mem param.A.id loopState
                    in
                    let borrowed =
                      List.filter_map
                        (fun (param, argument) ->
                          match argument with
                          | A.Var source
                            when inState param
                                 && Option.is_none (ownerOf definitions source)
                                 && (not (isNonRcSentinel definitions source))
                                 && exists
                                      (fun typ ->
                                        P.rcShapeNeedsBorrowedRetain
                                          (Shape.outerShapeForType ctx typ))
                                      (M.find_opt source definitions.types) ->
                              Some source
                          | _ -> None)
                        pairs
                    in
                    let moved =
                      List.filter_map
                        (fun (param, argument) ->
                          match argument with
                          | A.Var source when inState param ->
                              ownerOf definitions source
                          | _ -> None)
                        pairs
                    in
                    let others =
                      List.filter_map
                        (fun (param, argument) ->
                          match argument with
                          | A.Var source when not (inState param) -> Some source
                          | _ -> None)
                        pairs
                    in
                    let movedSet = Set.of_list moved in
                    let dying =
                      Set.diff (Set.diff (Set.diff used needed) transferred)
                        rawTransfer
                    in
                    let remaining = Set.diff dying movedSet in
                    let early =
                      Set.diff
                        (Set.inter remaining
                           (liveOwners definitions (Set.of_list borrowed)))
                        (liveOwners definitions (Set.of_list others))
                    in
                    let worthIt =
                      (not onlyNeeded)
                      || List.exists
                           (fun source ->
                             not
                               (Set.is_empty
                                  (Set.inter dying
                                     (liveOwners definitions
                                        (Set.singleton source)))))
                           borrowed
                    in
                    if
                      worthIt
                      && List.length moved = Set.cardinal movedSet
                      && Set.is_empty (Set.diff remaining early)
                      && not
                           (List.exists
                              (fun source ->
                                exists
                                  (fun owner -> Set.mem owner movedSet)
                                  (projectionOwner definitions source))
                              others)
                    then Some (A.Call (target, args), borrowed, movedSet, early)
                    else None)
              in
              let operation, stateBindings, next, types, jumpTransfer =
                match
                  match ownedJump with
                  | Some _ -> ownedJump
                  | None -> directTransfer
                with
                | None -> (operation, [], next, types, Set.empty)
                | Some (operation, borrowed, moved, early) ->
                    let bindings, next, types =
                      List.fold_left
                        (fun (bindings, next, types) source ->
                          let binding, next, (id, typ) =
                            retain ctx definitions source next
                          in
                          (bindings @ [ binding ], next, M.add id typ types))
                        ([], next, types) borrowed
                    in
                    let bindings, next, types =
                      Set.fold
                        (fun owner (bindings, next, types) ->
                          let binding, next, (id, typ) =
                            release ctx definitions owner next
                          in
                          (bindings @ [ binding ], next, M.add id typ types))
                        early (bindings, next, types)
                    in
                    (operation, bindings, next, types, Set.union moved early)
              in
              (* Only a self call whose result the block returns becomes a
                 backedge; any other self call retains at entry like a
                 caller, so this frame still releases what it passed. *)
              let frontierCandidates, copies =
                match (tailCall, operation) with
                | Some (returned, target, args), A.Call (callee, _)
                  when target = func.S.id && returned = id
                       && callee = target && Option.is_none ownedJump ->
                    let owners =
                      List.filter_map
                        (fun ((param : A.typedParam), argument) ->
                          if Set.mem param.A.id frontier then
                            match argument with
                            | A.Var source -> ownerOf definitions source
                            | _ -> None
                          else None)
                        (List.combine func.S.typedParams args)
                    in
                    (* A jump skips the entry retains. Move a dying list once
                       and retain it once per additional destination, even
                       when two aliases were defined in an earlier block. *)
                    let moved, copies =
                      List.fold_left
                        (fun (moved, copies) owner ->
                          if Set.mem owner moved then (moved, owner :: copies)
                          else (Set.add owner moved, copies))
                        (Set.empty, []) owners
                    in
                    if List.for_all (Calls.scalarList func) copies then
                      (moved, copies)
                    else (Set.empty, [])
                | _ -> (Set.empty, [])
              in
              (* The next iteration releases its loop state once that state
                 is dead, so no other argument may point into it. *)
              let frontierCandidates =
                match operation with
                | A.Call (_, args) when not (Set.is_empty frontierCandidates) ->
                    let others =
                      List.filter_map
                        (fun ((param : A.typedParam), argument) ->
                          match argument with
                          | A.Var source when not (Set.mem param.A.id frontier) ->
                              projectionOwner definitions source
                          | _ -> None)
                        (List.combine func.S.typedParams args)
                    in
                    if List.exists (fun owner -> Set.mem owner frontierCandidates) others
                    then Set.empty
                    else frontierCandidates
                | _ -> frontierCandidates
              in
              let otherDead =
                Set.diff
                  (Set.diff
                     (Set.diff (Set.diff used needed) frontierCandidates)
                     transferred)
                  rawTransfer
              in
              let frontierTransfer =
                if Set.is_empty otherDead then frontierCandidates else Set.empty
              in
              (* This transfer already relies on jumping past the entry
                 retains. Make the jump explicit before verification, since
                 a nested consuming call can put these units in its domain. *)
              let operation =
                match operation with
                | A.Call (target, args) when not (Set.is_empty frontierTransfer) ->
                    A.TailCall (target, args)
                | _ -> operation
              in
              let stateBindings, next, types =
                if Set.is_empty frontierTransfer then (stateBindings, next, types)
                else
                  List.fold_left
                    (fun (bindings, next, types) owner ->
                      let binding, next, (id, typ) =
                        retain ctx definitions owner next
                      in
                      (binding :: bindings, next, M.add id typ types))
                    (stateBindings, next, types) copies
              in
              let transferred =
                Set.union transferred
                  (Set.union rawTransfer (Set.union frontierTransfer jumpTransfer))
              in
              let dead = Set.diff (Set.diff used needed) transferred in
              let dead =
                if
                  Set.mem id definitions.owned
                  && (not (Set.mem id needed))
                  && not (Set.mem id transferred)
                then Set.add id dead
                else dead
              in
              let deferredHere =
                if selfRecursive then Set.empty
                else if Set.mem id output then dead
                else
                  let deferred = Set.diff dead releaseEarly in
                  (* A discarded dictionary has no consumer to authorize
                     early release of its keys or values. Private raw count
                     probes can still observe those edges within this scope. *)
                  if Set.mem id dead && dictionaryOwnsChildren id then
                    Set.add id deferred
                  else deferred
              in
              let operation, deferredHere =
                match operation with
                | A.Call (target, (A.Var source :: _ as args)) when not selfRecursive -> (
                    match ownerOf definitions source with
                    | Some owner
                      when Set.mem owner dead
                           && exists (Calls.eligibleCollection ctx)
                                (M.find_opt owner definitions.types) -> (
                        match uniqueSetCall ctx definitions target args with
                        | Some update ->
                            (* Release a dying accumulator before the next update,
                               including roots otherwise deferred to output. *)
                            (update, Set.remove owner deferredHere)
                        | None -> (operation, deferredHere))
                    | _ -> (operation, deferredHere))
                | _ -> (operation, deferredHere)
              in
              let dead = Set.diff dead deferredHere in
              let projectedUpdate =
                match operation with
                | A.Call (target, (A.Var source :: rest as args))
                  when Option.is_none (ownerOf definitions source)
                       && Set.mem source transferable -> (
                    match projectionOwner definitions source with
                    | Some owner
                      when (Set.mem owner dead || Set.mem owner deferredHere)
                           && Set.mem owner transferable
                           && exists
                                (Calls.projectionOwnerType ctx)
                                (M.find_opt owner definitions.types)
                           && exists
                                (Calls.eligibleCollection ctx)
                                (M.find_opt source definitions.types) ->
                        let otherUses =
                          List.fold_right ANFEffects.addAtomUse rest Set.empty
                        in
                        if Set.mem owner (liveOwners definitions otherUses) then
                          None
                        else
                          Option.map
                            (fun update -> (source, owner, update))
                            (uniqueHelperCall definitions.funcReg target args)
                    | _ -> None)
                | _ -> None
              in
              (* A projection owns no unit while its parent is live. Retain the
                 field before dropping the dead parent, then release that unit
                 after the uniqueness-checked update. A shared parent leaves
                 a second unit on the field and the helper still copies. *)
              let ( operation,
                    stateBindings,
                    dead,
                    deferredHere,
                    next,
                    types,
                    fieldRelease ) =
                match projectedUpdate with
                | None ->
                    ( operation,
                      stateBindings,
                      dead,
                      deferredHere,
                      next,
                      types,
                      [] )
                | Some (source, owner, update) ->
                    let inc, next, (incId, incType) =
                      retain ctx definitions source next
                    in
                    let drop, next, (dropId, dropType) =
                      release ctx definitions owner next
                    in
                    let dec, next, (decId, decType) =
                      release ctx definitions source next
                    in
                    let types =
                      M.add decId decType
                        (M.add dropId dropType (M.add incId incType types))
                    in
                    ( update,
                      stateBindings @ [ inc; drop ],
                      Set.remove owner dead,
                      Set.remove owner deferredHere,
                      next,
                      types,
                      [ dec ] )
              in
              let resultRetain, next, types =
                match operation with
                | (A.BorrowedCall _ | A.IfValue _)
                  when Set.mem id definitions.owned ->
                    let binding, next, (id, typ) =
                      retain ctx definitions id next
                    in
                    ([ binding ], next, M.add id typ types)
                | _ -> ([], next, types)
              in
              let releases, next, types =
                Set.fold
                  (fun owner (bindings, next, types) ->
                    let binding, next, (id, typ) =
                      release ctx definitions owner next
                    in
                    (binding :: bindings, next, M.add id typ types))
                  dead ([], next, types)
              in
              ( operations @ captureBindings @ reuseBindings @ stateBindings
                @ ((id, operation) :: resultRetain)
                @ fieldRelease @ List.rev releases,
                next,
                types,
                Set.union deferred deferredHere ))
            ([], next, types, Set.empty)
            block.S.operations
        in
        let operations, next, types =
          List.fold_left appendRelease (operations, next, types)
            (descending deferred)
        in
        (S.LabelMap.add label { block with S.operations } blocks, next, types))
      func.S.blocks
      (S.LabelMap.empty, initial, func.S.freshValueTypes)
  in
  let blocks, next, types =
    match
      ( S.LabelMap.find_opt func.S.entry func.S.blocks,
        S.LabelMap.find_opt func.S.entry blocks )
    with
    | Some original, Some entry when not selfRecursive -> (
        match entry.S.terminator with
        | S.Branch _ ->
            let owners =
              Set.inter
                (Set.of_list (List.map fst original.S.operations))
                (Set.diff definitions.owned collections)
            in
            let move =
              Set.inter
                (Set.of_list
                   (List.filter_map
                      (fun (_, operation) -> releaseSource operation)
                      entry.S.operations))
                owners
            in
            let entry =
              {
                entry with
                S.operations =
                  List.filter
                    (fun (_, operation) ->
                      not
                        (exists
                           (fun id -> Set.mem id move)
                           (releaseSource operation)))
                    entry.S.operations;
              }
            in
            let blocks = S.LabelMap.add func.S.entry entry blocks in
            S.LabelMap.fold
              (fun label block (blocks, next, types) ->
                match block.S.terminator with
                | S.Return _ ->
                    let operations, next, types =
                      List.fold_left appendRelease
                        (block.S.operations, next, types)
                        (descending move)
                    in
                    ( S.LabelMap.add label { block with S.operations } blocks,
                      next,
                      types )
                | _ -> (blocks, next, types))
              blocks (blocks, next, types)
        | _ -> (blocks, next, types))
    | _ -> (blocks, next, types)
  in
  let appendBindings operations owners next types =
    Set.fold
      (fun owner state -> appendRelease state owner)
      owners (operations, next, types)
  in
  let predecessors = SSAOptimization.predecessorCounts func in
  let blocks, next, types =
    S.LabelMap.fold
      (fun label _ (blocks, next, types) ->
        let block =
          match S.LabelMap.find_opt label blocks with
          | Some block -> block
          | None -> Crash.crash "SSA RC: block disappeared during cleanup"
        in
        let unused =
          List.fold_left
            (fun unused (p : A.typedParam) ->
              if
                Set.mem p.A.id definitions.owned
                && not (Set.mem p.A.id (getBlockLive label liveness.L.atEntry))
              then Set.add p.A.id unused
              else unused)
            Set.empty block.S.parameters
        in
        let drops, next, types = appendBindings [] unused next types in
        let block = { block with S.operations = drops @ block.S.operations } in
        match block.S.terminator with
        | S.Return (A.Var id) ->
            let owner = ownerOf definitions id in
            let needsRetain =
              match M.find_opt id definitions.types with
              | Some typ ->
                  P.rcShapeNeedsBorrowedRetain (Shape.outerShapeForType ctx typ)
                  && Option.is_none owner
              | None -> false
            in
            let operations, next, types =
              if needsRetain then
                let binding, next, (id, typ) = retain ctx definitions id next in
                (block.S.operations @ [ binding ], next, M.add id typ types)
              else (block.S.operations, next, types)
            in
            let live =
              liveOwners definitions
                (getBlockLive label liveness.L.atTerminator)
            in
            let owners =
              match owner with
              | Some owner -> Set.remove owner live
              | None -> live
            in
            let operations, next, types =
              appendBindings operations owners next types
            in
            ( S.LabelMap.add label { block with S.operations } blocks,
              next,
              types )
        | S.Return _ -> (S.LabelMap.add label block blocks, next, types)
        | S.Jump (successor, args) ->
            let target =
              match S.LabelMap.find_opt successor blocks with
              | Some target -> target
              | None -> Crash.crash "SSA RC: missing jump successor"
            in
            if List.length target.S.parameters <> List.length args then
              Crash.crash
                "SSA RC: jump argument count does not match parameters";
            let pairs = List.combine target.S.parameters args in
            (* A backedge redefines every target parameter simultaneously.
               Only free variables must survive under their old names. *)
            let required =
              List.fold_left
                (fun live (p : A.typedParam) -> Set.remove p.A.id live)
                (getBlockLive successor liveness.L.atEntry)
                target.S.parameters
              |> liveOwners definitions
            in
            (* An owner still live in the successor keeps its reference, so
               the parameter needs its own. *)
            let bindings, next, types, transferred =
              List.fold_left
                (fun (bindings, next, types, transferred)
                     ((param : A.typedParam), arg) ->
                  if not (Set.mem param.A.id definitions.owned) then
                    (bindings, next, types, transferred)
                  else
                    match arg with
                    | A.Var source when not (isNonRcSentinel definitions source)
                      -> (
                        match ownerOf definitions source with
                        | Some owner
                          when (not (Set.mem owner transferred))
                               && not (Set.mem owner required) ->
                            (bindings, next, types, Set.add owner transferred)
                        | _ ->
                            let binding, next, (id, typ) =
                              retain ctx definitions source next
                            in
                            ( bindings @ [ binding ],
                              next,
                              M.add id typ types,
                              transferred ))
                    | _ -> (bindings, next, types, transferred))
                ([], next, types, Set.empty)
                pairs
            in
            let before =
              liveOwners definitions
                (getBlockLive label liveness.L.atTerminator)
            in
            let immediate = function
              | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TInt128
              | AST.TUInt8 | AST.TUInt16 | AST.TUInt32 | AST.TUInt64
              | AST.TUInt128 | AST.TInt | AST.TBool | AST.TFloat64 | AST.TChar
              | AST.TDateTime | AST.TUnit ->
                  true
              | _ -> false
            in
            let borrowed =
              List.fold_left
                (fun owners ((param : A.typedParam), arg) ->
                  match arg with
                  | A.Var source when immediate param.A.typ ->
                      Set.union owners
                        (liveOwners definitions (Set.singleton source))
                  | A.Var source
                    when Set.mem param.A.id definitions.owned
                         && Option.is_none (ownerOf definitions source)
                         && not (isNonRcSentinel definitions source) ->
                      Set.union owners
                        (liveOwners definitions (Set.singleton source))
                  | _ -> owners)
                Set.empty pairs
            in
            let owners =
              Set.diff
                (Set.diff (Set.union before borrowed) required)
                transferred
            in
            let operations, next, types =
              appendBindings (block.S.operations @ bindings) owners next types
            in
            ( S.LabelMap.add label { block with S.operations } blocks,
              next,
              types )
        | S.Branch (condition, yes, no) ->
            let before =
              liveOwners definitions
                (getBlockLive label liveness.L.atTerminator)
            in
            let add (blocks, next, types) successor =
              let owners =
                Set.diff before
                  (liveOwners definitions
                     (getBlockLive successor liveness.L.atEntry))
              in
              let bindings, next, types = appendBindings [] owners next types in
              if bindings = [] then (successor, (blocks, next, types))
              else if S.LabelMap.find_opt successor predecessors = Some 1 then
                let prepend (b : S.block) =
                  { b with S.operations = bindings @ b.S.operations }
                in
                let blocks =
                  S.LabelMap.update successor (Option.map prepend) blocks
                in
                (successor, (blocks, next, types))
              else
                (* A shared successor may also be reached without the owner.
                   Split just the edge that owes a release. *)
                let fresh =
                  match S.LabelMap.max_binding_opt blocks with
                  | Some (S.Label n, _) -> S.Label (n + 1)
                  | None -> Crash.crash "SSA RC: no branch source"
                in
                let edge =
                  {
                    S.label = fresh;
                    parameters = [];
                    operations = bindings;
                    terminator = S.Jump (successor, []);
                  }
                in
                (fresh, (S.LabelMap.add fresh edge blocks, next, types))
            in
            let yes, state = add (blocks, next, types) yes in
            let no, (blocks, next, types) = add state no in
            let block =
              { block with S.terminator = S.Branch (condition, yes, no) }
            in
            (S.LabelMap.add label block blocks, next, types))
      blocks (blocks, next, types)
  in
  let entry =
    match S.LabelMap.find_opt func.S.entry blocks with
    | Some block -> block
    | None -> Crash.crash "SSA RC: missing entry block"
  in
  let retained =
    match selfTail with
    | OwningEntry _ -> Set.empty
    | ConsumingEntry _ -> Set.diff definitions.ownedParams frontier
    | _ -> definitions.ownedParams
  in
  let unused =
    match selfTail with
    | ConsumingEntry _ ->
        Set.diff frontier (getBlockLive func.S.entry liveness.L.atEntry)
    | _ -> Set.empty
  in
  let drops, next, types = appendBindings [] unused next types in
  let retains, _, types =
    Set.fold
      (fun parameter (bindings, next, types) ->
        let binding, next, (id, typ) = retain ctx definitions parameter next in
        (binding :: bindings, next, M.add id typ types))
      retained ([], next, types)
  in
  let blocks =
    S.LabelMap.add func.S.entry
      {
        entry with
        S.operations = List.rev retains @ drops @ entry.S.operations;
      }
      blocks
  in
  ( definitions,
    {
      func with
      S.blocks;
      freshValueTypes = types;
      entryRetained = Set.elements retained;
    } )

(*
   A Dict or List set whose input this function releases right after the
   call, with nothing in between reading a value made before it, may update
   that collection in place where its count is 1 (see Stdlib.Dict.__setHelper
   and Stdlib.List.__setAtHelper). The call either still takes the `unique`
   flag, or the flag was specialized away as false and the call moves to the
   matching unique helper.
*)
let markUniqueSets ctx definitions (func : S.functionDef) =
  let rec releasedNext value fresh = function
    | (_, A.RefCountDec (A.Var released, _, _, _)) :: _ when released = value -> true
    (* Releasing another value cannot observe the collection. *)
    | (_, (A.RefCountDec _ | A.RefCountDecString _ | A.RefCountDecBlob _ | A.RefCountDecInt _))
      :: rest ->
        releasedNext value fresh rest
    | (id, operation) :: rest ->
        Set.subset (ANFEffects.cexprTempUses operation) fresh
        && releasedNext value (Set.add id fresh) rest
    | [] -> false
  in
  let rec mark = function
    | (id, (A.Call (target, (A.Var value :: _ as args)) as call)) :: rest -> (
        match uniqueSetCall ctx definitions target args with
        | Some updated when releasedNext value (Set.singleton id) rest ->
            (id, updated) :: mark rest
        | _ -> (id, call) :: mark rest)
    | operation :: rest -> operation :: mark rest
    | [] -> []
  in
  {
    func with
    S.blocks =
      S.LabelMap.map
        (fun block -> { block with S.operations = mark block.S.operations })
        func.S.blocks;
  }

let insertBlockLocal ?(ownListWalks = false) ?(targets = FunctionIdMap.empty)
    ctx frontier selfTail func =
  let definitions, inserted =
    insertBlockLocalOperations ~ownListWalks ~targets ctx frontier selfTail func
  in
  markUniqueSets ctx definitions inserted
