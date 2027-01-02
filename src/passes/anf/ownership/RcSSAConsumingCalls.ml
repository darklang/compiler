(* RcSSAConsumingCalls.ml - Infer demand for ownership over typed SSA edges. *)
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

let nonObservable ctx typ =
  EscapeAnalysisFacts.isScalarType typ
  || EscapeAnalysisFacts.hasNonObservableDestruction ctx.RcTypeFacts.typeReg
       (MemoryPlanning.sumShapes ctx.RcTypeFacts.shapes)
       true typ

(* Moving an owner can advance destruction. Only collections whose children
   cannot run user-visible finalizers may transfer along these paths. *)
let listElement ctx = function
  | AST.TList elem when nonObservable ctx elem -> Some elem
  | _ -> None

let listType ctx typ = Option.is_some (listElement ctx typ)

let dictionaryType ctx = function
  | AST.TDict (key, value) -> nonObservable ctx key && nonObservable ctx value
  | _ -> false

let transferRepresentation = function
  | AST.TList _ | AST.TRecord _ | AST.TTuple _ | AST.TSum _ | AST.TDict _ ->
      true
  | _ -> false

let eligibleCollection ctx typ = listType ctx typ || dictionaryType ctx typ

(* A fixed block that owns a collection may transfer the collection once
   all other uses of the block are dead. A stream in any field excludes
   the whole owner, including a stream in another variant. *)
let projectionOwnerType ctx = function
  | (AST.TRecord _ | AST.TTuple _ | AST.TSum _) as typ ->
      let rec containsCollection = function
        | MemoryModel.TaggedListShape _ | MemoryModel.DictRoot _ -> true
        | MemoryModel.FixedBlock (_, fields) ->
            List.exists containsCollection fields
        | MemoryModel.BoxedSum (_, fields, variants) ->
            List.exists (fun (_, shape) -> containsCollection shape) fields
            || List.exists
                 (fun variant ->
                   List.exists
                     (fun (_, shape) -> containsCollection shape)
                     variant.MemoryModel.fieldShapes)
                 variants
        | _ -> false
      in
      nonObservable ctx typ
      && containsCollection (RcShapePlanning.rcShapeForType ctx typ)
  | _ -> false

let blockType ctx = function
  | AST.TRecord _ as typ ->
      EscapeAnalysisFacts.hasNonObservableDestruction ctx.RcTypeFacts.typeReg
        (MemoryPlanning.sumShapes ctx.RcTypeFacts.shapes)
        false typ
  | AST.TSum (name, _) as typ -> (
      (* A transparent unary wrapper may have a boxed sum as its payload.
         Its root belongs to that payload, not to the wrapper. *)
      let sums = MemoryPlanning.sumShapes ctx.RcTypeFacts.shapes in
      match StringOrder.Map.find_opt name sums with
      | Some { MemoryModel.payloads = [ (tag, Some _) ]; unaryPayloadTags; _ }
        when MemoryModel.IntSet.mem tag unaryPayloadTags ->
          false
      | Some _ when nonObservable ctx typ -> (
          match RcShapePlanning.outerShapeForType ctx typ with
          | MemoryModel.BoxedSum (16, _, _) -> true
          | _ -> false)
      | _ -> false)
  | _ -> false

let collectionTransfer ctx typ =
  eligibleCollection ctx typ || projectionOwnerType ctx typ

let eligibleTransfer ctx typ = blockType ctx typ || collectionTransfer ctx typ

let checkedElement ctx = function
  | AST.TSum
      ( "Darklang.Stdlib.Result.Result",
        [ xs; AST.TSum ("Darklang.Stdlib.List.IndexError", []) ] ) ->
      listElement ctx xs
  | _ -> None

let checkedListResult ctx typ = Option.is_some (checkedElement ctx typ)

let borrowMode ctx typ =
  if
    MemoryPlanning.rcShapeNeedsOwnedScopeRelease
      (RcShapePlanning.outerShapeForType ctx typ)
  then O.BorrowedCallParameter
  else O.UnmanagedCallParameter

(* A single published variant per final type avoids a power set of versions
   for functions with several interchangeable list arguments. A parameter
   matching the element is borrowed, even when it is itself a list. *)
let collectionSignature ctx typ : O.callSignature option =
  match typ with
  | AST.TFunction (params, result) when dictionaryType ctx result -> (
      match List.partition (( = ) result) params with
      | [ _ ], _ ->
          let parameters =
            List.map
              (fun typ ->
                if typ = result then O.ConsumedCallParameter
                else borrowMode ctx typ)
              params
          in
          Some { O.parameters; result = O.ProducedCallResult }
      | _ -> None)
  | AST.TFunction (params, result) ->
      let element =
        match result with
        | AST.TList _ -> listElement ctx result
        | _ -> checkedElement ctx result
      in
      (* A scalar exit still consumes the accumulators. Only a produced
         result transfers an owned reference back to the caller. *)
      let scalar = EscapeAnalysisFacts.isScalarType result in
      if
        (not scalar) && Option.is_none element
        && not (projectionOwnerType ctx result)
      then None
      else
        let rec modes acc : AST.semanticType list -> O.callSignature option =
          function
          | [] ->
              if List.mem O.ConsumedCallParameter acc then
                Some
                  {
                    O.parameters = List.rev acc;
                    result =
                      (if scalar then O.UnmanagedCallResult
                       else O.ProducedCallResult);
                  }
              else None
          | typ :: rest when EscapeAnalysisFacts.isScalarType typ ->
              modes (O.UnmanagedCallParameter :: acc) rest
          | typ :: rest when Some typ = element ->
              modes (borrowMode ctx typ :: acc) rest
          | typ :: rest when collectionTransfer ctx typ ->
              modes (O.ConsumedCallParameter :: acc) rest
          | typ :: rest
            when List.exists (projectionOwnerType ctx) params
                 && nonObservable ctx typ ->
              modes (borrowMode ctx typ :: acc) rest
          | _ -> None
        in
        modes [] params
  | _ -> None

(* A constructor update can borrow its other arguments. In particular a String
   argument may be a field of the accumulator. Transfer selection keeps
   such a lender alive and falls back to the ordinary call when necessary. *)
let blockSignature ctx typ : O.callSignature option =
  match typ with
  | AST.TFunction (params, result) -> (
      let scalar = EscapeAnalysisFacts.isScalarType result in
      (* Preserve the single record accumulator when a scalar-returning
         loop also borrows a sum. For a constructor result its nominal type
         identifies the possible accumulator. *)
      let candidates =
        if not scalar then List.filter (( = ) result) params
        else
          match
            List.filter (function AST.TRecord _ -> true | _ -> false) params
          with
          | [] -> List.filter (blockType ctx) params
          | records -> records
      in
      match candidates with
      | [ state ]
        when blockType ctx state && List.for_all (nonObservable ctx) params ->
          let parameters =
            List.map
              (fun typ ->
                if typ = state then O.ConsumedCallParameter
                else borrowMode ctx typ)
              params
          in
          Some
            {
              O.parameters;
              result =
                (if scalar then O.UnmanagedCallResult else O.ProducedCallResult);
            }
      | _ -> None)
  | _ -> None

let transferValue ctx (func : S.functionDef) id =
  Option.fold ~none:false ~some:(eligibleTransfer ctx)
    (M.find_opt id func.S.freshValueTypes)

let edges ctx (func : S.functionDef) ~fields add state =
  let connectField owner state = function
    | A.Var field when transferValue ctx func field -> add owner field state
    | _ -> state
  in
  S.LabelMap.fold
    (fun _ block state ->
      let state =
        List.fold_left
          (fun state (id, op) ->
            match op with
            | (A.Atom (A.Var source) | A.TypedAtom (A.Var source, _))
              when transferValue ctx func id && transferValue ctx func source ->
                add id source state
            | (A.TupleGet (A.Var source, _) | A.RecordGet (_, A.Var source, _))
              when fields && transferValue ctx func id
                   && transferValue ctx func source ->
                add id source state
            | A.TupleAlloc values
            | A.RecordAlloc (_, values)
            | A.RecordClone (_, _, values)
              when fields && transferValue ctx func id ->
                List.fold_left (connectField id) state values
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
              | A.Var source when eligibleTransfer ctx p.A.typ ->
                  add p.A.id source state
              | _ -> state)
            state target.S.parameters args
      | _ -> state)
    func.S.blocks state

let scalarList (func : S.functionDef) source =
  match M.find_opt source func.S.freshValueTypes with
  | Some (AST.TList elem) -> EscapeAnalysisFacts.isScalarType elem
  | _ -> false

let scalarListTest func = function
  | A.Prim ((A.Eq | A.Neq), A.Var source, A.IntLiteral (A.Int64 0L))
  | A.Prim ((A.Eq | A.Neq), A.IntLiteral (A.Int64 0L), A.Var source) ->
      scalarList func source
  | _ -> false

(* RC keeps a freshly allocated sum as a tuple of its concrete fields for
   cheap destruction. Only an actual constructor provides the nominal type
   for a transfer. Never admit an arbitrary pair based on its layout. *)
let transferTypes (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ block types ->
      List.fold_left
        (fun types (id, op) ->
          match op with
          | A.RecordAlloc ({ A.valueType = AST.TSum _ as typ; _ }, _) ->
              M.add id typ types
          | _ -> types)
        types block.S.operations)
    func.S.blocks func.S.freshValueTypes

let transferable ctx (func : S.functionDef) =
  (* A pattern can test for [] and copy a scalar head before the list
     moves. Check the source element type, since the word returned by the
     same erased helper can also be a borrowed pointer. *)
  let scalarHead op =
    Option.fold ~none:false ~some:(scalarList func)
      (SSAListPatterns.borrowedHead ctx.RcTypeFacts.funcReg op)
  in
  let values =
    M.fold
      (fun id typ set ->
        if eligibleTransfer ctx typ then Set.add id set else set)
      (transferTypes func) Set.empty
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
              | A.RecordClone _ ->
                  excluded
              | A.RecordReuse (_, { A.valueType = AST.TSum _; _ }, _, _) ->
                  (* The old owner cannot move again. A boxed sum result
                     can join the copy arm and feed the next iteration.
                     Records keep their existing loop ownership policy. *)
                  ANFEffects.addCExprUses op excluded
              | A.Prim _ when scalarListTest func op -> Set.add id excluded
              | A.BorrowedCall _ when scalarHead op -> Set.add id excluded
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
        edges ctx func ~fields:false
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
let demanded graph seen seeds =
  let rec walk seen = function
    | [] -> seen
    | node :: todo when Seen.mem node seen -> walk seen todo
    | node :: todo ->
        let next = Option.value ~default:[] (Graph.find_opt node graph) in
        walk (Seen.add node seen) (List.rev_append next todo)
  in
  walk seen seeds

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

let maxWorkerSize = 1024

let workerSize (func : S.functionDef) =
  S.LabelMap.fold
    (fun _ b n -> n + 1 + List.length b.S.operations)
    func.S.blocks 0

let plan ~reuseBlocks ~isListUpdate ctx functions =
  let signature typ =
    match collectionSignature ctx typ with
    | None when reuseBlocks -> blockSignature ctx typ
    | result -> result
  in
  let registry = ctx.RcTypeFacts.funcReg in
  let isUpdate name typ =
    isListUpdate name
    ||
    match typ with
    | AST.TFunction (head :: _, result) ->
        head = result && dictionaryType ctx head
        && (String.starts_with ~prefix:"Darklang.Stdlib.Dict.__setHelper_" name
           || String.starts_with ~prefix:"Darklang.Stdlib.Dict.__removeHelper_"
                name)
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
                  List.fold_left2
                    (fun inputs (p : A.typedParam) mode ->
                      if mode = O.ConsumedCallParameter then
                        Set.add p.A.id inputs
                      else inputs)
                    Set.empty func.S.typedParams signature.O.parameters
                in
                let size = workerSize func in
                if
                  size > maxWorkerSize
                  || not (Set.subset inputs (transferable ctx func))
                then candidates
                else
                  let returns =
                    S.LabelMap.fold
                      (fun _ b ids ->
                        match b.S.terminator with
                        | S.Return (A.Var id) when transferValue ctx func id ->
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
        (* Even callers without a worker can feed a call result into an
           update. Keep their edges in the demand graph. *)
        let caller = func.S.id in
        let graph =
          edges ctx func ~fields:true
            (fun dst src -> connect (caller, dst) (caller, src))
            graph
        in
        calls func
          (fun result callee args (graph, seeds) ->
            match F.tryFind callee candidates with
            | Some (called, _, inputs, returns, _) ->
                let graph =
                  List.fold_left2
                    (fun graph (param : A.typedParam) arg ->
                      match arg with
                      | A.Var value when Set.mem param.A.id inputs ->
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
  (* Keeping an outer block alive for reuse can force a copy of a list or
     dictionary projected from it. Give the existing collection demand
     priority, then propagate new block demand through the same graph. *)
  let collections = demanded graph Seen.empty seeds in
  let guarded, blockSeeds =
    if not reuseBlocks then (F.empty, [])
    else
      F.fold
        (fun ((guarded, seeds) as state) id
             ((func : S.functionDef), _, inputs, _, _) ->
          let tryInput (param : A.typedParam) =
            let key = (id, param.A.id) in
            match param.A.typ with
            | (AST.TRecord _ | AST.TSum _)
              when Set.mem param.A.id inputs && blockType ctx param.A.typ
                   && not (Seen.mem key collections) ->
                Option.map
                  (fun worker -> (F.add id worker guarded, key :: seeds))
                  (SSAEscapeAnalysis.reuseParameter ctx.RcTypeFacts.typeReg
                     (MemoryPlanning.sumShapes ctx.RcTypeFacts.shapes)
                     func param)
            | _ -> None
          in
          (* At most one guard candidate per worker. *)
          Option.value ~default:state
            (List.find_map tryInput func.S.typedParams))
        (F.empty, []) candidates
  in
  let needed = demanded graph collections blockSeeds in
  (* Bound optional code growth across the unit. Omitted entries keep
     their original ABI, including calls from other selected workers. *)
  let plan, _ =
    F.fold
      (fun (plan, budget) id
           ((func : S.functionDef), signature, inputs, _, size) ->
        let func, size =
          match F.tryFind id guarded with
          | Some worker -> (worker, workerSize worker)
          | None -> (func, size)
        in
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
