(* RcSSAExclusiveLists.ml - Carry exclusive list storage through consuming calls.
   A transferred unit alone says nothing about the root's children. Only
   constructors with private descendants start a chain of exclusive calls. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module O = OwnedIR
module F = FunctionIdMap
module Set = SpecializationIdentity.FunctionSet
module V = ANFEffects.TempSet
module M = RcTypeFacts.TempMap
module B = S.LabelMap
module L = RcSSAValueLiveness

let ( let* ) = Option.bind
let list = AST.TList AST.TInt64
let int = AST.TInt64
let prefix = "Darklang.Stdlib.List."

let named registry target name params result =
  F.tryFind target registry
  = Some (prefix ^ name, AST.TFunction (params, result))

let fresh registry target =
  match F.tryFind target registry with
  | Some
      ( ( "Darklang.Stdlib.List.range" | "Darklang.Stdlib.List.__range"
        | "Darklang.Stdlib.List.repeat_i64" ),
        AST.TFunction ([ AST.TInt64; AST.TInt64 ], AST.TList AST.TInt64) ) ->
      true
  | _ -> false

let optionInt = AST.TSum ("Darklang.Stdlib.Option.Option", [ int ])

(* A copied integer cannot keep the list or any of its descendants alive.
   Check the source type as well as the helper signature because a word
   read from an erased list could be a borrowed pointer. *)
let readsList registry types owners result op =
  let owned source =
    V.mem source owners && M.find_opt source types = Some list
  in
  let index = function
    | A.IntLiteral (A.Int64 _) -> true
    | A.Var id -> M.find_opt id types = Some int
    | _ -> false
  in
  match op with
  | A.Call (target, [ A.Var source ]) when owned source ->
      named registry target "length_i64" [ list ] int
      || named registry target "__length_i64" [ list ] int
  | A.Call (target, [ A.Var source; i ]) when owned source && index i ->
      M.find_opt result types = Some optionInt
      && named registry target "getAt_i64" [ list; int ] optionInt
      || M.find_opt result types = Some int
         && named registry target "__digitsGetAt_i64" [ list; int ] int
  | _ -> false

type entry = {
  id : AST.functionId;
  name : string;
  contract : O.callSignature;
  published : bool;
}

(* Keep the transfer ABI. The stronger precondition belongs to a private
   generated identity, never to the ordinary consuming entry. *)
let entries ~audit registry contracts =
  F.fold
    (fun entries target (contract : O.callSignature) ->
      match F.tryFind target registry with
      | Some (name, (AST.TFunction (params, result) as typ))
        when ((result = list && contract.O.result = O.ProducedCallResult)
             || EscapeAnalysisFacts.isScalarType result
                && contract.O.result = O.UnmanagedCallResult)
             && List.length params = List.length contract.O.parameters
             && List.mem list params
             && List.for_all2
                  (fun typ mode ->
                    if typ = list then mode = O.ConsumedCallParameter
                    else
                      EscapeAnalysisFacts.isScalarType typ
                      && mode = O.UnmanagedCallParameter)
                  params contract.O.parameters ->
          (* A prebuilt unchecked worker cannot discharge an audit. *)
          let name = name ^ if audit then "$exclusiveAudit" else "$exclusive" in
          let id = AST.generatedFunctionId name in
          let published = F.tryFind id registry = Some (name, typ) in
          F.add target { id; name; contract; published } entries
      | _ -> entries)
    F.empty contracts

(* The specialized ABI requires a distinct owner for every list. Check the
   actuals together before transferring any of them, including on swaps. *)
let inputs entry args =
  let rec collect owners scalars modes args =
    match (modes, args) with
    | [], [] when V.disjoint owners scalars -> Some owners
    | O.ConsumedCallParameter :: modes, A.Var source :: args
      when not (V.mem source owners) ->
        collect (V.add source owners) scalars modes args
    | O.UnmanagedCallParameter :: modes, arg :: args ->
        collect owners (ANFEffects.addAtomUse arg scalars) modes args
    | _ -> None
  in
  collect V.empty V.empty entry.contract.O.parameters args

type candidate = { worker : S.functionDef; calls : Set.t; writes : bool }

(* Follow disjoint current owners. Every list operand must be accounted for,
   including uses of a name superseded by a move. Passing a list to an
   opaque call, retaining it, capturing it or projecting storage ends the
   proof. A join must agree on the remaining owners on every edge. *)
let prove registry entries overwrite audit (func : S.functionDef) entry =
  let scalar id =
    match M.find_opt id func.S.freshValueTypes with
    | Some typ -> EscapeAnalysisFacts.isScalarType typ
    | None -> false
  in
  let uses op =
    V.filter (fun id -> not (scalar id)) (ANFEffects.cexprTempUses op)
  in
  let move owners source dest = V.add dest (V.remove source owners) in
  let isUpdate target = function
    | [ A.BoolLiteral true ] ->
        named registry target "__setAtHelper_i64"
          [ list; int; int; AST.TBool ]
          list
    | [] -> named registry target "__setAtUnique_i64" [ list; int; int ] list
    | _ -> false
  in
  (* A scalar exit may fold, release or otherwise use the final list.
     Preserve the original suffix and its cleanup. No later operation on
     this path may assume exclusivity, even in a successor block. *)
  let finish calls writes acc rest =
    if entry.contract.O.result = O.UnmanagedCallResult then
      Some (None, calls, writes, List.rev_append acc rest)
    else None
  in
  let rec operations owners calls writes acc = function
    | [] -> Some (Some owners, calls, writes, List.rev acc)
    | (id, (A.Call (target, A.Var source :: index :: value :: flags) as op))
      :: (drop, A.RefCountDec (A.Var released, _, _, _))
      :: rest
      when V.mem source owners && released = source && isUpdate target flags
           && V.equal (uses op) (V.singleton source)
           && M.find_opt drop func.S.freshValueTypes = Some AST.TUnit ->
        (* The store borrows the path. Forward the same unit, replacing the
           old helper's produced reference and balancing release together. *)
        let store =
          A.Call (overwrite, [ A.Var source; index; value; A.BoolLiteral audit ])
        in
        operations (move owners source id) calls true
          ((id, A.Atom (A.Var source)) :: (drop, store) :: acc)
          rest
    | ((id, op) as bind) :: rest as remaining -> (
        let used = uses op in
        (* The checked read returns a separate box. Its tag, payload and
           release do not touch the list. Keep the original cleanup on
           both the Some and None paths. *)
        let optionUse =
          match op with
          | A.TupleGet (A.Var box, (0 | 1)) | A.RefCountDec (A.Var box, _, _, _)
            ->
              M.find_opt box func.S.freshValueTypes = Some optionInt
          | _ -> false
        in
        if
          (scalar id && (V.is_empty used || optionUse))
          || readsList registry func.S.freshValueTypes owners id op
        then operations owners calls writes (bind :: acc) rest
        else if not (V.subset used owners) then
          finish calls writes acc remaining
        else
          match op with
          | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
            when V.mem source owners
                 && M.find_opt id func.S.freshValueTypes = Some list ->
              operations (move owners source id) calls writes (bind :: acc) rest
          | A.Call (target, args) -> (
              match F.tryFind target entries with
              | Some callee
                when Option.fold ~none:false ~some:(V.equal used)
                       (inputs callee args) ->
                  let calls = Set.add target calls in
                  let acc = (id, A.Call (callee.id, args)) :: acc in
                  let remaining = V.diff owners used in
                  if callee.contract.O.result = O.UnmanagedCallResult then
                    finish calls writes acc rest
                  else operations (V.add id remaining) calls writes acc rest
              | _ -> finish calls writes acc remaining)
          | _ -> finish calls writes acc remaining)
  in
  let jump owners label args =
    let* block = B.find_opt label func.S.blocks in
    (* Read all incoming names before introducing any destination. An
       argument can move once, even when two parameters trade places. *)
    let rec pair remaining moved params args =
      match (params, args) with
      | [], [] when V.disjoint remaining moved ->
          Some (label, Some (V.union remaining moved))
      | (p : A.typedParam) :: ps, A.Var source :: rest
        when p.A.typ = list && V.mem source remaining ->
          pair (V.remove source remaining) (V.add p.A.id moved) ps rest
      | (p : A.typedParam) :: ps, arg :: rest
        when scalar p.A.id
             && V.for_all scalar (ANFEffects.addAtomUse arg V.empty) ->
          pair remaining moved ps rest
      | _ -> None
    in
    pair owners V.empty block.S.parameters args
  in
  let rec visit seen blocks calls writes = function
    | [] ->
        if B.cardinal blocks <> B.cardinal func.S.blocks then None
        else
          Some
            {
              worker = { func with S.id = entry.id; name = entry.name; blocks };
              calls;
              writes;
            }
    | (label, owners) :: todo -> (
        match B.find_opt label seen with
        | Some prior ->
            if Option.equal V.equal prior owners then
              visit seen blocks calls writes todo
            else None
        | None -> (
            let* block = B.find_opt label func.S.blocks in
            let seen = B.add label owners seen in
            let* owners, calls, writes, operations =
              match owners with
              | Some ids -> operations ids calls writes [] block.S.operations
              | None -> finish calls writes [] block.S.operations
            in
            let continue =
              visit seen
                (B.add label { block with S.operations } blocks)
                calls writes
            in
            match block.S.terminator with
            | S.Return _ when entry.contract.O.result = O.UnmanagedCallResult ->
                continue todo
            | S.Return (A.Var id)
              when Option.fold ~none:false ~some:(V.mem id) owners ->
                continue todo
            | S.Return _ -> None
            | S.Jump (label, args) ->
                let* edge =
                  match owners with
                  | Some ids -> jump ids label args
                  | None -> Some (label, None)
                in
                continue (edge :: todo)
            | S.Branch (_, yes, no) ->
                continue ((yes, owners) :: (no, owners) :: todo)))
  in
  let* owners =
    inputs entry (List.map (fun p -> A.Var p.A.id) func.S.typedParams)
  in
  visit B.empty B.empty Set.empty false [ (func.S.entry, Some owners) ]

(* Admit recursive groups together. Every dependency must prove the same
   conditional guarantee, and the group must reach an actual store. *)
let closure entries candidates root =
  let rec walk seen writes = function
    | [] -> if writes then Some seen else None
    | id :: todo when Set.mem id seen -> walk seen writes todo
    | id :: todo ->
        let* entry = F.tryFind id entries in
        let seen = Set.add id seen in
        if entry.published then walk seen true todo
        else
          let* candidate = F.tryFind id candidates in
          walk seen
            (writes || candidate.writes)
            (Set.fold List.cons candidate.calls todo)
  in
  walk Set.empty false [ root ]

(* A proven read preserves the input. Other operations end the proof
   for every operand. Only a last-use copy or the produced result of a
   proven worker can carry it to a new name. *)
let rewrite registry available needed (func : S.functionDef) =
  let starts _ block =
    List.exists
      (function _, A.Call (target, _) -> fresh registry target | _ -> false)
      block.S.operations
  in
  if not (B.exists starts func.S.blocks) then (needed, func)
  else
    let live = lazy (L.analyze func) in
    let lastUse result sources =
      match M.find_opt result (Lazy.force live).L.afterDefinition with
      | Some after -> V.disjoint sources after
      | None -> Crash.crash "Missing exclusive list operation liveness"
    in
    let block incoming block =
      let step (ops, freshValues, needed) ((result, op) as bind) =
        let used = ANFEffects.cexprTempUses op in
        let remaining = V.diff freshValues used in
        let bind, freshValues, needed =
          match op with
          | _
            when readsList registry func.S.freshValueTypes freshValues result op
            ->
              (bind, freshValues, needed)
          | A.Call (target, args) -> (
              match F.tryFind target available with
              | Some (entry, group)
                when Option.fold ~none:false
                       ~some:(fun ids ->
                         V.subset ids freshValues && lastUse result ids)
                       (inputs entry args) ->
                  let next =
                    if entry.contract.O.result = O.ProducedCallResult then
                      V.add result remaining
                    else remaining
                  in
                  ( (result, A.Call (entry.id, args)),
                    next,
                    Set.union needed group )
              | _ when fresh registry target ->
                  (bind, V.add result remaining, needed)
              | _ -> (bind, remaining, needed))
          | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
            when V.mem source freshValues
                 && M.find_opt result func.S.freshValueTypes = Some list
                 && lastUse result used ->
              (bind, V.add result remaining, needed)
          | _ -> (bind, remaining, needed)
        in
        (bind :: ops, freshValues, needed)
      in
      let ops, outgoing, group =
        List.fold_left step ([], incoming, Set.empty) block.S.operations
      in
      ({ block with S.operations = List.rev ops }, outgoing, group)
    in
    (* Read all arguments before assigning the parameters. A swap can
       move both owners. Sending one list twice, or keeping its old name
       live beside the new one, destroys the proof for both names. *)
    let jump owners label args =
      if V.is_empty owners || args = [] then owners
      else
        let params, live =
          match
            ( B.find_opt label func.S.blocks,
              B.find_opt label (Lazy.force live).L.atEntry )
          with
          | Some target, Some ids -> (target.S.parameters, ids)
          | _ -> Crash.crash "Missing exclusive list jump target"
        in
        let outer =
          List.fold_left
            (fun ids (p : A.typedParam) -> V.remove p.A.id ids)
            live params
        in
        let used, shared =
          List.fold_left
            (fun ((used, shared) as state) -> function
              | A.Var id when V.mem id used -> (used, V.add id shared)
              | A.Var id -> (V.add id used, shared)
              | _ -> state)
            (V.empty, outer) args
        in
        List.fold_left2
          (fun ids (p : A.typedParam) arg ->
            match arg with
            | A.Var src
              when p.A.typ = list && V.mem src owners && not (V.mem src shared)
              ->
                V.add p.A.id ids
            | _ -> ids)
          (V.diff (V.inter owners outer) used)
          params args
    in
    (* A branch can use the same private input once on either path. At
       joins intersect the evidence from every reachable predecessor.
       Reprocess the original operations when a backedge weakens it, and
       publish only the workers needed by the final rewrites. *)
    let rec visit seen = function
      | [] -> seen
      | (label, incoming) :: rest -> (
          match B.find_opt label seen with
          | Some (prior, _, _) when V.subset prior incoming -> visit seen rest
          | prior ->
              let incoming =
                match prior with
                | None -> incoming
                | Some (ids, _, _) -> V.inter ids incoming
              in
              let original =
                match B.find_opt label func.S.blocks with
                | Some b -> b
                | None -> Crash.crash "Missing exclusive list block"
              in
              let rewritten, owners, group = block incoming original in
              let seen = B.add label (incoming, rewritten, group) seen in
              let todo =
                match original.S.terminator with
                | S.Return _ -> rest
                | S.Jump (label, args) ->
                    (label, jump owners label args) :: rest
                | S.Branch (_, yes, no) -> (yes, owners) :: (no, owners) :: rest
              in
              visit seen todo)
    in
    let needed, blocks =
      B.fold
        (fun label (_, block, group) (needed, blocks) ->
          (Set.union group needed, B.add label block blocks))
        (visit B.empty [ (func.S.entry, V.empty) ])
        (needed, func.S.blocks)
    in
    (needed, { func with S.blocks })

let specialize ~audit ~publish registry contracts functions =
  let entries = entries ~audit registry contracts in
  let overwrite = AST.namedFunctionId (prefix ^ "__overwriteExclusive") in
  let candidates, _ =
    if
      not
        (named registry overwrite "__overwriteExclusive"
           [ list; int; int; AST.TBool ]
           AST.TUnit)
    then (F.empty, 0)
    else
      List.fold_left
        (fun ((candidates, budget) as state) (func : S.functionDef) ->
          match F.tryFind func.S.id entries with
          | Some entry
            when (not entry.published) && func.S.entryRetained = []
                 && func.S.returnOwnership = A.OwnedReturn -> (
              let size =
                B.fold
                  (fun _ b n -> n + 1 + List.length b.S.operations)
                  func.S.blocks 0
              in
              if size > 96 || size > budget then state
              else
                match prove registry entries overwrite audit func entry with
                | None -> state
                | Some candidate ->
                    (F.add func.S.id candidate candidates, budget - size))
          | _ -> state)
        (F.empty, 2048) functions
  in
  let available, seeds =
    F.fold
      (fun ((available, seeds) as state) id entry ->
        match closure entries candidates id with
        | None -> state
        | Some group ->
            let seeds =
              if publish && not entry.published then Set.union group seeds
              else seeds
            in
            (F.add id (entry, group) available, seeds))
      (F.empty, Set.empty) entries
  in
  if F.isEmpty available then (functions, [], contracts)
  else
    let needed, functions =
      List.fold_left_map (rewrite registry available) seeds functions
    in
    let workers, contracts =
      Set.fold
        (fun id (workers, contracts) ->
          match F.tryFind id entries with
          | None -> Crash.crash "Missing exclusive list entry"
          | Some entry ->
              let workers =
                match F.tryFind id candidates with
                | Some candidate -> candidate.worker :: workers
                | None -> workers
              in
              (workers, F.add entry.id entry.contract contracts))
        needed ([], contracts)
    in
    (functions, workers, contracts)
