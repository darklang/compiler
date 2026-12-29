(* RcSSAConsumingCalls.ml - Infer demand for collection ownership over typed SSA edges. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module Set = RcValueFacts.TempSet
module M = RcTypeFacts.TempMap
module O = OwnedIR
module F = FunctionIdMap

type target = { worker : AST.functionId; signature : O.callSignature }

type plan = {
  targets : target F.t;
  contracts : O.callSignature F.t;
  workers : (AST.functionId * Set.t * S.functionDef) list;
}

(* Releasing these list elements cannot invoke an observable destructor. *)
let listType = function
  | AST.TList elem -> EscapeAnalysisFacts.isScalarType elem
  | _ -> false

let dictionaryType = function
  | AST.TDict (AST.TInt64, (AST.TInt64 | AST.TBool)) -> true
  | _ -> false

let eligibleCollection typ = listType typ || dictionaryType typ

let checkedListResult = function
  | AST.TSum
      ( "Darklang.Stdlib.Result.Result",
        [ xs; AST.TSum ("Darklang.Stdlib.List.IndexError", []) ] ) ->
      listType xs
  | _ -> false

(* Preserve the single matching dictionary accumulator convention at any
   position. A worker cannot consume a dictionary and a list together. *)
let eligibleSignature params result =
  if dictionaryType result then
    match List.partition (fun typ -> typ = result) params with
    | [ _ ], rest ->
        List.for_all
          (function AST.TInt64 | AST.TBool -> true | _ -> false)
          rest
    | _ -> false
  else
    (listType result || checkedListResult result)
    && List.exists listType params
    && List.for_all
         (fun typ -> listType typ || EscapeAnalysisFacts.isScalarType typ)
         params

(* A single published variant per final type avoids a power set of versions
   for functions with several interchangeable list arguments. *)
let signature : AST.semanticType -> O.callSignature option = function
  | AST.TFunction (params, result) when eligibleSignature params result ->
      Some
        {
          O.parameters =
            List.map
              (fun typ ->
                if eligibleCollection typ then O.ConsumedCallParameter
                else O.UnmanagedCallParameter)
              params;
          result = O.ProducedCallResult;
        }
  | _ -> None

let collectionValue (func : S.functionDef) id =
  Option.fold ~none:false ~some:eligibleCollection
    (M.find_opt id func.S.freshValueTypes)

let edges (func : S.functionDef) add state =
  S.LabelMap.fold
    (fun _ block state ->
      let state =
        List.fold_left
          (fun state (id, op) ->
            match op with
            | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
              when collectionValue func id && collectionValue func source ->
                add id source state
            | _ -> state)
          state block.S.operations
      in
      match block.S.terminator with
      | S.Jump (label, args) ->
          let target =
            match S.LabelMap.find_opt label func.S.blocks with
            | Some target -> target
            | None -> Crash.crash "Missing collection flow successor"
          in
          List.fold_left2
            (fun state (p : A.typedParam) arg ->
              match arg with
              | A.Var source when eligibleCollection p.A.typ ->
                  add p.A.id source state
              | _ -> state)
            state target.S.parameters args
      | _ -> state)
    func.S.blocks state

let transferable (func : S.functionDef) =
  let values =
    M.fold
      (fun id typ set -> if eligibleCollection typ then Set.add id set else set)
      func.S.freshValueTypes Set.empty
  in
  if Set.is_empty values then values
  else
    let excluded =
      S.LabelMap.fold
        (fun _ block excluded ->
          List.fold_left
            (fun excluded (id, op) ->
              match op with
              | A.Call _ | A.Print _ | A.RecordGet _ | A.TupleGet _
              | A.TupleAlloc _ | A.ClosureAlloc _ | A.RecordAlloc _
              | A.RecordClone _ | A.RecordReuse _ ->
                  excluded
              | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
                when Set.mem id values
                     && M.find_opt id func.S.freshValueTypes
                        = M.find_opt source func.S.freshValueTypes ->
                  excluded
              | _ -> ANFEffects.addCExprUses op (Set.add id excluded))
            excluded block.S.operations)
        func.S.blocks Set.empty
    in
    (* Do not let a copy or a join hide a raw pointer, capture through an
     unknown primitive, or an unsupported source on a different path. *)
    let rec close excluded =
      let next =
        edges func
          (fun a b set ->
            if Set.mem a set || Set.mem b set then Set.add a (Set.add b set)
            else set)
          excluded
      in
      if Set.equal next excluded then Set.diff values excluded else close next
    in
    close excluded

module Vertex = struct
  type t = AST.functionId * A.tempId

  let compare = Stdlib.compare
end

module Graph = Map.Make (Vertex)
module Seen = Stdlib.Set.Make (Vertex)

(* Traverse backwards once per value, even for mutual recursion. Edges
   run from formal to actual, call result to possible return origins, and
   block parameter to each incoming argument. A returned origin can itself
   be another call. These are demand facts only, never uniqueness proofs. *)
let demanded graph seeds =
  let rec walk seen = function
    | [] -> seen
    | node :: todo when Seen.mem node seen -> walk seen todo
    | node :: todo ->
        let next = Option.value ~default:[] (Graph.find_opt node graph) in
        walk (Seen.add node seen) (List.rev_append next todo)
  in
  walk Seen.empty seeds

let connect dst src =
  Graph.update dst (fun prior -> Some (src :: Option.value ~default:[] prior))

let target name (signature : O.callSignature) =
  let positions =
    List.mapi
      (fun n mode ->
        if mode = O.ConsumedCallParameter then Some (string_of_int n) else None)
      signature.O.parameters
    |> List.filter_map Fun.id
  in
  let name = name ^ "$consume" ^ String.concat "_" positions in
  (name, { worker = AST.generatedFunctionId name; signature })

let addTarget original target plan =
  {
    plan with
    targets = F.add original target plan.targets;
    contracts = F.add target.worker target.signature plan.contracts;
  }

let plan ~isListUpdate registry functions =
  let isUpdate name typ =
    isListUpdate name
    ||
    match typ with
    | AST.TFunction (head :: _, result) ->
        head = result && dictionaryType head
        && String.starts_with ~prefix:"Darklang.Stdlib.Dict.__setHelper_" name
    | _ -> false
  in
  let empty = { targets = F.empty; contracts = F.empty; workers = [] } in
  let published id plan =
    match F.tryFind id registry with
    | Some (name, typ) -> (
        match signature typ with
        | None -> plan
        | Some signature ->
            let name, t = target name signature in
            if F.tryFind t.worker registry = Some (name, typ) then
              addTarget id t plan
            else plan)
    | _ -> plan
  in
  let calls (func : S.functionDef) visit state =
    S.LabelMap.fold
      (fun _ block state ->
        List.fold_left
          (fun state (id, op) ->
            match op with
            | A.Call (callee, args) -> visit id callee args state
            | _ -> state)
          state block.S.operations)
      func.S.blocks state
  in
  let initial =
    List.fold_left
      (fun plan func -> calls func (fun _ id _ plan -> published id plan) plan)
      empty functions
  in
  let candidates =
    List.fold_left
      (fun candidates (func : S.functionDef) ->
        match F.tryFind func.S.id registry with
        | Some (name, typ)
          when (not (isUpdate name typ))
               && func.S.returnOwnership = A.OwnedReturn
               && not (F.containsKey func.S.id initial.targets) -> (
            match signature typ with
            | None -> candidates
            | Some signature ->
                let inputs =
                  List.filter_map
                    (fun (p : A.typedParam) ->
                      if eligibleCollection p.A.typ then Some p.A.id else None)
                    func.S.typedParams
                  |> Set.of_list
                in
                let size =
                  S.LabelMap.fold
                    (fun _ b n -> n + 1 + List.length b.S.operations)
                    func.S.blocks 0
                in
                if size > 1024 || not (Set.subset inputs (transferable func))
                then candidates
                else
                  let returns =
                    S.LabelMap.fold
                      (fun _ b ids ->
                        match b.S.terminator with
                        | S.Return (A.Var id) when collectionValue func id ->
                            id :: ids
                        | _ -> ids)
                      func.S.blocks []
                  in
                  F.add func.S.id
                    (func, signature, inputs, returns, size)
                    candidates)
        | _ -> candidates)
      F.empty functions
  in
  let graph, seeds =
    List.fold_left
      (fun (graph, seeds) (func : S.functionDef) ->
        (* A scalar-returning caller can still feed a selected result into
           an update, even though it has no worker of its own. *)
        let caller = func.S.id in
        let graph =
          edges func (fun dst src -> connect (caller, dst) (caller, src)) graph
        in
        calls func
          (fun result callee args (graph, seeds) ->
            match F.tryFind callee candidates with
            | Some (called, _, _, returns, _) ->
                let graph =
                  List.fold_left2
                    (fun graph (param : A.typedParam) arg ->
                      match arg with
                      | A.Var value when eligibleCollection param.A.typ ->
                          connect (callee, param.A.id) (caller, value) graph
                      | _ -> graph)
                    graph called.S.typedParams args
                in
                let graph =
                  List.fold_left
                    (fun g src -> connect (caller, result) (callee, src) g)
                    graph returns
                in
                (graph, seeds)
            | None ->
                let seed arg seeds =
                  match arg with
                  | A.Var id -> (caller, id) :: seeds
                  | _ -> seeds
                in
                let seeds =
                  match F.tryFind callee initial.targets with
                  | Some t ->
                      List.fold_left2
                        (fun seeds mode arg ->
                          if mode = O.ConsumedCallParameter then seed arg seeds
                          else seeds)
                        seeds t.signature.O.parameters args
                  | None -> (
                      match (F.tryFind callee registry, args) with
                      | Some (name, typ), first :: _ when isUpdate name typ ->
                          seed first seeds
                      | _ -> seeds)
                in
                (graph, seeds))
          (graph, seeds))
      (Graph.empty, []) functions
  in
  let needed = demanded graph seeds in
  (* Bound optional code growth across the unit. Omitted entries keep
     their original ABI, including calls from other selected workers. *)
  let plan, _ =
    F.fold
      (fun (plan, budget) id
           ((func : S.functionDef), signature, inputs, _, size) ->
        if
          size > budget
          || not (Set.exists (fun input -> Seen.mem (id, input) needed) inputs)
        then (plan, budget)
        else
          let name, t = target func.S.name signature in
          let worker = { func with S.name; id = t.worker } in
          let plan = addTarget id t plan in
          ( { plan with workers = (id, inputs, worker) :: plan.workers },
            budget - size ))
      (initial, 8192) candidates
  in
  plan
