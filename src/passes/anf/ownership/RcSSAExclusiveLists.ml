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
             && List.filter (( = ) list) params = [ list ]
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

let input entry args =
  let rec find earlier modes args =
    match (modes, args) with
    | O.ConsumedCallParameter :: rest, A.Var source :: later
      when List.length rest = List.length later
           && (not (ANFEffects.atomsUseTemp source earlier))
           && not (ANFEffects.atomsUseTemp source later) ->
        Some source
    | O.UnmanagedCallParameter :: modes, arg :: args ->
        find (arg :: earlier) modes args
    | _ -> None
  in
  find [] entry.contract.O.parameters args

type candidate = { worker : S.functionDef; calls : Set.t; writes : bool }

(* Follow a single current owner. Every list operand must be accounted for,
   including uses of a name superseded by a move. Passing a list to an
   opaque call, retaining it, capturing it or projecting storage ends the
   proof. A join must agree about the remaining owner on every edge. *)
let prove registry entries overwrite audit (func : S.functionDef) entry =
  let scalar id =
    match M.find_opt id func.S.freshValueTypes with
    | Some typ -> EscapeAnalysisFacts.isScalarType typ
    | None -> false
  in
  let only owner op =
    V.for_all (fun id -> id = owner || scalar id) (ANFEffects.cexprTempUses op)
  in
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
  let rec operations owner calls writes acc = function
    | [] -> Some (Some owner, calls, writes, List.rev acc)
    | (id, (A.Call (target, A.Var source :: index :: value :: flags) as op))
      :: (drop, A.RefCountDec (A.Var released, _, _, _))
      :: rest
      when source = owner && released = owner && isUpdate target flags
           && only owner op
           && M.find_opt drop func.S.freshValueTypes = Some AST.TUnit ->
        (* The store borrows the path. Forward the same unit, replacing the
           old helper's produced reference and balancing release together. *)
        let store =
          A.Call (overwrite, [ A.Var owner; index; value; A.BoolLiteral audit ])
        in
        operations id calls true
          ((id, A.Atom (A.Var owner)) :: (drop, store) :: acc)
          rest
    | ((id, op) as bind) :: rest as remaining -> (
        if not (only owner op) then finish calls writes acc remaining
        else if (not (ANFEffects.cexprUsesTemp owner op)) && scalar id then
          operations owner calls writes (bind :: acc) rest
        else
          match op with
          | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
            when source = owner
                 && M.find_opt id func.S.freshValueTypes = Some list ->
              operations id calls writes (bind :: acc) rest
          | A.Call (target, [ A.Var source ])
            when source = owner
                 && named registry target "length_i64" [ list ] int ->
              operations owner calls writes (bind :: acc) rest
          | A.Call (target, args) -> (
              match F.tryFind target entries with
              | Some callee when input callee args = Some owner ->
                  let calls = Set.add target calls in
                  let acc = (id, A.Call (callee.id, args)) :: acc in
                  if callee.contract.O.result = O.UnmanagedCallResult then
                    finish calls writes acc rest
                  else operations id calls writes acc rest
              | _ -> finish calls writes acc remaining)
          | _ -> finish calls writes acc remaining)
  in
  let jump owner label args =
    let* block = B.find_opt label func.S.blocks in
    let rec pair moved params args =
      match (params, args) with
      | [], [] -> Some (label, Some (Option.value ~default:owner moved))
      | (p : A.typedParam) :: ps, arg :: rest ->
          if p.A.typ = list && arg = A.Var owner && moved = None then
            pair (Some p.A.id) ps rest
          else if scalar p.A.id && not (ANFEffects.atomUsesTemp owner arg) then
            pair moved ps rest
          else None
      | _ -> None
    in
    pair None block.S.parameters args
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
    | (label, owner) :: todo -> (
        match B.find_opt label seen with
        | Some prior ->
            if prior = owner then visit seen blocks calls writes todo else None
        | None -> (
            let* block = B.find_opt label func.S.blocks in
            let seen = B.add label owner seen in
            let* owner, calls, writes, operations =
              match owner with
              | Some id -> operations id calls writes [] block.S.operations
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
            | S.Return (A.Var id) when Some id = owner -> continue todo
            | S.Return _ -> None
            | S.Jump (label, args) ->
                let* edge =
                  match owner with
                  | Some id -> jump id label args
                  | None -> Some (label, None)
                in
                continue (edge :: todo)
            | S.Branch (_, yes, no) ->
                continue ((yes, owner) :: (no, owner) :: todo)))
  in
  let* owner =
    input entry (List.map (fun p -> A.Var p.A.id) func.S.typedParams)
  in
  visit B.empty B.empty Set.empty false [ (func.S.entry, Some owner) ]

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

(* Seed only within a block. One syntactic use alone would not exclude a
   call on a back edge executing several times for the same allocation. *)
let rewrite registry available needed (func : S.functionDef) =
  let starts _ block =
    List.exists
      (function _, A.Call (target, _) -> fresh registry target | _ -> false)
      block.S.operations
  in
  if not (B.exists starts func.S.blocks) then (needed, func)
  else
    let uses = SSAOptimization.useCounts func in
    let block label block (blocks, needed) =
      let step (ops, freshValues, needed) ((result, op) as bind) =
        let bind, exclusive, needed =
          match op with
          | A.Call (target, args) -> (
              match F.tryFind target available with
              | Some (entry, group)
                when Option.fold ~none:false
                       ~some:(fun id -> V.mem id freshValues)
                       (input entry args) ->
                  ( (result, A.Call (entry.id, args)),
                    entry.contract.O.result = O.ProducedCallResult,
                    Set.union needed group )
              | _ -> (bind, fresh registry target, needed))
          | A.Atom (A.Var source) | A.TypedAtom (A.Var source, _) ->
              (bind, V.mem source freshValues, needed)
          | _ -> (bind, false, needed)
        in
        let freshValues =
          if exclusive && M.find_opt result uses = Some 1 then
            V.add result freshValues
          else freshValues
        in
        (bind :: ops, freshValues, needed)
      in
      let ops, _, needed =
        List.fold_left step ([], V.empty, needed) block.S.operations
      in
      (B.add label { block with S.operations = List.rev ops } blocks, needed)
    in
    let blocks, needed = B.fold block func.S.blocks (B.empty, needed) in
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
