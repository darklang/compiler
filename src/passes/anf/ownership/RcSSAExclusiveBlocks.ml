(* RcSSAExclusiveBlocks.ml - Specialize consuming calls for private records and boxed sums. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module O = OwnedIR
module Calls = RcSSAConsumingCalls
module F = FunctionIdMap
module Set = SpecializationIdentity.FunctionSet
module V = ANFEffects.TempSet
module M = RcTypeFacts.TempMap
module B = S.LabelMap

let blockType = function AST.TRecord _ | AST.TSum _ -> true | _ -> false

type entry = {
  source : A.tempId;
  index : int;
  id : AST.functionId;
  name : string;
  contract : O.callSignature;
}

(* Only one input gets the stronger contract. Its children can still be
   shared and each one keeps its own retain and release operations. *)
let entry (func : S.functionDef) (contract : O.callSignature) =
  let rec input index found params modes =
    match (params, modes) with
    | [], [] -> found
    | (p : A.typedParam) :: ps, O.ConsumedCallParameter :: ms ->
        if Option.is_some found || not (blockType p.A.typ) then None
        else input (index + 1) (Some (index, p.A.id)) ps ms
    | _ :: ps, (O.UnmanagedCallParameter | O.BorrowedCallParameter) :: ms ->
        input (index + 1) found ps ms
    | _ -> None
  in
  match input 0 None func.S.typedParams contract.O.parameters with
  | Some (index, source) ->
      let name = func.S.name ^ "$exclusiveBlock" in
      let parameters =
        List.mapi
          (fun i mode -> if i = index then O.UniqueCallParameter else mode)
          contract.O.parameters
      in
      Some
        {
          source;
          index;
          id = AST.generatedFunctionId name;
          name;
          contract = { contract with O.parameters };
        }
  | None -> None

type facts = { calls : AST.functionId M.t; tests : A.tempId M.t; fresh : bool }

let empty = { calls = M.empty; tests = M.empty; fresh = true }

(* Compute on the final RC operations. In particular a retain, a capture,
   a raw conversion or a call with unknown effects ends the proof. Only a
   field read leaves the outer block untouched. *)
let analyze entries producers initial (func : S.functionDef) =
  let guards =
    lazy
      (let defs =
         B.fold
           (fun _ b acc ->
             List.fold_left (fun m (id, op) -> M.add id op m) acc b.S.operations)
           func.S.blocks M.empty
       in
       RcSSAContractVerification.reuseGuards func defs)
  in
  let uses = lazy (SSAOptimization.useCounts func) in
  let once id = M.find_opt id (Lazy.force uses) = Some 1 in
  let block ~lastUse incoming block =
    let step (owners, facts) (id, op) =
      let used = ANFEffects.cexprTempUses op in
      let remaining = V.diff owners used in
      let fresh () = V.add id remaining in
      match op with
      | A.RecordGet _ | A.TupleGet _ -> (owners, facts)
      | (A.RecordAlloc (desc, _) | A.RecordClone (desc, _, _))
        when blockType desc.A.valueType ->
          (fresh (), facts)
      | A.RecordReuse (_, desc, A.Var source, _)
        when blockType desc.A.valueType && lastUse id (V.singleton source) ->
          (* Reuse already requires a private block at the write, including
             on the checked arm of a worker with an unknown input. *)
          (fresh (), facts)
      | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
        when V.mem source owners && lastUse id used
             && Option.fold ~none:false ~some:blockType
                  (M.find_opt id func.S.freshValueTypes) ->
          (fresh (), facts)
      | A.RawGet (A.Var source, _, _) when V.mem source owners -> (
          match M.find_opt id (Lazy.force guards) with
          | Some test when once id && once test ->
              (owners, { facts with tests = M.add test id facts.tests })
          | _ -> (remaining, facts))
      | A.Call (target, args) ->
          let next = if Set.mem target producers then fresh () else remaining in
          let eligible (callee : entry) =
            match List.nth_opt args callee.index with
            | Some (A.Var source) when V.mem source owners ->
                lastUse id (V.singleton source)
                && List.fold_left
                     (fun n arg -> if arg = A.Var source then n + 1 else n)
                     0 args
                   = 1
            | _ -> false
          in
          if Option.fold ~none:false ~some:eligible (F.tryFind target entries)
          then (next, { facts with calls = M.add id target facts.calls })
          else (next, facts)
      | _ -> (remaining, facts)
    in
    let owners, facts =
      List.fold_left step (incoming, empty) block.S.operations
    in
    let fresh =
      match block.S.terminator with
      | S.Return (A.Var id) -> V.mem id owners
      | S.Return _ -> false
      | _ -> true
    in
    (owners, { facts with fresh })
  in
  let union _ x _ = Some x in
  B.fold
    (fun _ facts all ->
      {
        calls = M.union union all.calls facts.calls;
        tests = M.union union all.tests facts.tests;
        fresh = all.fresh && facts.fresh;
      })
    (RcSSAExclusiveFlow.analyze ~eligible:blockType ~initial func block)
    empty

let targets facts =
  M.fold (fun _ target set -> Set.add target set) facts.calls Set.empty

(* An input can pass through several workers, including a recursive group.
   First work backwards from useful writes, then forwards from actual
   exclusive calls. Unspecialized entries remain available to shared inputs. *)
let reachable next seeds =
  let rec visit seen = function
    | [] -> seen
    | id :: rest when Set.mem id seen -> visit seen rest
    | id :: rest -> visit (Set.add id seen) (Set.fold List.cons (next id) rest)
  in
  visit Set.empty (Set.elements seeds)

let rewrite ~audit entries facts (func : S.functionDef) =
  let call ((id, op) as binding) =
    match op with
    | A.Call (_, args) -> (
        match
          Option.bind (M.find_opt id facts.calls) (fun target ->
              F.tryFind target entries)
        with
        | Some entry -> (id, A.Call (entry.id, args))
        | None -> binding)
    | _ -> binding
  in
  let blocks =
    if M.is_empty facts.calls then func.S.blocks
    else
      B.map
        (fun b -> { b with S.operations = List.map call b.S.operations })
        func.S.blocks
  in
  if M.is_empty facts.tests then { func with S.blocks }
  else
    let preds = SSAOptimization.predecessorCounts func in
    (* Only remove the dedicated copy arm. RC insertion can place releases
       between the test and branch, so preserve all other operations. *)
    let fold label original ((blocks, types, gen) as state) =
      match original.S.terminator with
      | S.Branch (A.Var test, yes, no) -> (
          match
            ( M.find_opt test facts.tests,
              B.find_opt yes blocks,
              B.find_opt no blocks )
          with
          | ( Some count,
              Some { S.terminator = S.Jump (join, _); _ },
              Some ({ S.terminator = S.Jump (other, _); _ } as copy) )
            when join = other && yes <> no
                 && B.find_opt no preds = Some 1
                 && List.mem_assoc count original.S.operations
                 && List.mem_assoc test original.S.operations ->
              if audit then
                let id, gen = A.freshVar gen in
                let check =
                  (id, A.RuntimeError "Expected a unique block at reuse")
                in
                let copy =
                  { copy with S.operations = check :: copy.S.operations }
                in
                (B.add no copy blocks, M.add id AST.TUnit types, gen)
              else
                let operations =
                  List.filter
                    (fun (id, _) -> id <> test && id <> count)
                    original.S.operations
                in
                let block =
                  { original with S.operations; terminator = S.Jump (yes, []) }
                in
                (B.add label block (B.remove no blocks), types, gen)
          | _ -> state)
      | _ -> state
    in
    let blocks, freshValueTypes, _ =
      B.fold fold blocks
        (blocks, func.S.freshValueTypes, S.freshValueGenerator func)
    in
    { func with S.blocks; freshValueTypes }

let specialize ~audit contracts functions =
  (* Bound the extra local versions independently of the checked ones. *)
  let entries, _ =
    List.fold_left
      (fun ((entries, budget) as state) (func : S.functionDef) ->
        match F.tryFind func.S.id contracts with
        | Some contract
          when func.S.entryRetained = []
               && func.S.returnOwnership = A.OwnedReturn -> (
            match entry func contract with
            | None -> state
            | Some entry ->
                let size = Calls.workerSize func in
                if size > Calls.maxWorkerSize || size > budget then state
                else (F.add func.S.id entry entries, budget - size))
        | _ -> state)
      (F.empty, 4096) functions
  in
  let unchanged = (functions, [], contracts) in
  if F.isEmpty entries then unchanged
  else
    (* Only promise a private result for a function returning a new or
       recycled block on every path, even when its incoming block was shared.
       An identity return or a field read defeats that guarantee. *)
    let producers =
      List.fold_left
        (fun set (func : S.functionDef) ->
          if
            blockType func.S.returnType
            && func.S.returnOwnership = A.OwnedReturn
            && (analyze F.empty Set.empty V.empty func).fresh
          then Set.add func.S.id set
          else set)
        Set.empty functions
    in
    let candidates, parents, writes =
      List.fold_left
        (fun ((candidates, parents, writes) as state) (func : S.functionDef) ->
          match F.tryFind func.S.id entries with
          | None -> state
          | Some entry ->
              let facts =
                analyze entries producers (V.singleton entry.source) func
              in
              let parents =
                Set.fold
                  (fun target parents ->
                    F.change target
                      (fun callers ->
                        Some
                          (Set.add func.S.id
                             (Option.value ~default:Set.empty callers)))
                      parents)
                  (targets facts) parents
              in
              let writes =
                if M.is_empty facts.tests then writes
                else Set.add func.S.id writes
              in
              (F.add func.S.id (func, entry, facts) candidates, parents, writes))
        (F.empty, F.empty, Set.empty)
        functions
    in
    if Set.is_empty writes then unchanged
    else
      let useful =
        reachable
          (fun id -> Option.value ~default:Set.empty (F.tryFind id parents))
          writes
      in
      let entries = F.filter (fun id _ -> Set.mem id useful) entries in
      let roots, functions =
        List.fold_left_map
          (fun roots (func : S.functionDef) ->
            let calls _ block =
              List.exists
                (function
                  | _, A.Call (id, _) -> F.containsKey id entries | _ -> false)
                block.S.operations
            in
            if not (B.exists calls func.S.blocks) then (roots, func)
            else
              let facts = analyze entries producers V.empty func in
              ( Set.union roots (targets facts),
                rewrite ~audit entries facts func ))
          Set.empty functions
      in
      let candidate id =
        match F.tryFind id candidates with
        | Some c -> c
        | None -> Crash.crash "Missing exclusive block worker"
      in
      let needed =
        reachable
          (fun id ->
            let _, _, facts = candidate id in
            Set.inter useful (targets facts))
          roots
      in
      let workers, contracts =
        Set.fold
          (fun id (workers, contracts) ->
            let func, entry, facts = candidate id in
            let worker = rewrite ~audit entries facts func in
            let worker = { worker with S.id = entry.id; name = entry.name } in
            (worker :: workers, F.add entry.id entry.contract contracts))
          needed ([], contracts)
      in
      (functions, workers, contracts)
