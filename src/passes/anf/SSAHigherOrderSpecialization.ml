(*
   Callable facts are intersected at block parameters. Clones keep SSA value and
   block identities local to each function and replace closure calls with direct
   calls that receive captured values as ordinary parameters.
*)
(* SSAHigherOrderSpecialization.ml - Specialize known callable arguments on typed SSA blocks. *)
[@@@warning "-4-30"]

module A = ANF
module S = SSAANF
module M = InliningCommon.TempMap
module Set = ANFEffects.TempSet
module IntSet = DirectCallFacts.IntSet

type convention = ClosureValue | StaticFunction

type callable = {
  target : AST.functionId;
  captures : A.atom list;
  convention : convention;
}

type knownArgument = { index : int; callable : callable }
type request = { helper : AST.functionId; arguments : knownArgument list }

type shape = {
  values : A.typedParam list;
  captureTypes : AST.semanticType list;
  closureId : A.tempId option;
}

type rewrittenCallable = {
  target : AST.functionId;
  convention : convention;
  captures : A.typedParam list;
}

type specialization = {
  functions : S.functionDef list;
  cloneOrigins : AST.functionId FunctionIdMap.t;
}

let maxPairs = 16
let maxHelperNodes = 256
let maxTargetNodes = 32

let addInt left right =
  Int32.to_int (Int32.add (Int32.of_int left) (Int32.of_int right))

let operations (func : S.functionDef) =
  S.LabelMap.bindings func.S.blocks
  |> List.concat_map (fun (_, block) -> block.S.operations)

let tryItem index values = if index < 0 then None else List.nth_opt values index

let tryAtom (known : callable M.t) : A.atom -> callable option = function
  | A.Var id -> M.find_opt id known
  | A.FuncRef target ->
      Some { target; captures = []; convention = StaticFunction }
  | _ -> None

let instantiateReturn definitions returns name args =
  match
    (FunctionIdMap.tryFind name definitions, FunctionIdMap.tryFind name returns)
  with
  | Some (func : S.functionDef), Some (callable : callable)
    when List.length func.S.typedParams = List.length args ->
      let replacements =
        M.of_list
          (List.combine
             (List.map
                (fun (param : A.typedParam) -> param.A.id)
                func.S.typedParams)
             args)
      in
      Some
        {
          callable with
          captures =
            List.map
              (function
                | A.Var id as atom ->
                    Option.value ~default:atom (M.find_opt id replacements)
                | atom -> atom)
              callable.captures;
        }
  | _ -> None

let tryOperation definitions returns (known : callable M.t) :
    A.cExpr -> callable option = function
  | A.Atom atom | A.TypedAtom (atom, _) -> tryAtom known atom
  | A.IfValue (_, yes, no) -> (
      match (tryAtom known yes, tryAtom known no) with
      | Some left, Some right when left = right -> Some left
      | _ -> None)
  | A.ClosureAlloc (target, captures) ->
      Some { target; captures; convention = ClosureValue }
  | A.Call (name, args) | A.BorrowedCall (name, args) ->
      instantiateReturn definitions returns name args
  | _ -> None

let evaluateBlock definitions returns known (block : S.block) =
  List.fold_left
    (fun known (id, operation) ->
      match tryOperation definitions returns known operation with
      | Some callable -> M.add id callable known
      | None -> M.remove id known)
    known block.S.operations

let incomingFacts (func : S.functionDef) definitions returns facts =
  let edges =
    S.LabelMap.bindings func.S.blocks
    |> List.concat_map (fun (label, block) ->
        match S.LabelMap.find_opt label facts with
        | None -> []
        | Some known -> (
            let after = evaluateBlock definitions returns known block in
            let edge target args =
              match S.LabelMap.find_opt target func.S.blocks with
              | None ->
                  Crash.crash
                    "Higher-order specialization found a missing SSA block"
              | Some successor ->
                  let params =
                    M.of_list
                      (List.filter_map
                         (fun ((param : A.typedParam), atom) ->
                           Option.map
                             (fun callable -> (param.A.id, callable))
                             (tryAtom after atom))
                         (List.combine successor.S.parameters args))
                  in
                  let inherited =
                    List.fold_left
                      (fun known (param : A.typedParam) ->
                        M.remove param.A.id known)
                      after successor.S.parameters
                  in
                  [
                    ( target,
                      M.fold
                        (fun id callable known -> M.add id callable known)
                        params inherited );
                  ]
            in
            match block.S.terminator with
            | S.Return _ -> []
            | S.Jump (target, args) -> edge target args
            | S.Branch (_, yes, no) -> edge yes [] @ edge no []))
  in
  let groups =
    List.fold_left
      (fun groups (label, input) ->
        S.LabelMap.add label
          (Option.value ~default:[] (S.LabelMap.find_opt label groups)
          @ [ input ])
          groups)
      S.LabelMap.empty edges
  in
  S.LabelMap.map
    (function
      | [] -> M.empty
      | first :: rest ->
          M.filter
            (fun id callable ->
              List.for_all
                (fun input -> M.find_opt id input = Some callable)
                rest)
            first)
    groups

let blockFacts definitions returns (func : S.functionDef) =
  let rec solve remaining current =
    if remaining = 0 then current
    else
      let next =
        S.LabelMap.add func.S.entry M.empty
          (incomingFacts func definitions returns current)
      in
      if S.LabelMap.equal (M.equal ( = )) next current then current
      else solve (remaining - 1) next
  in
  solve
    (addInt
       (Int32.to_int
          (Int32.mul (Int32.of_int (S.LabelMap.cardinal func.S.blocks)) 4l))
       4)
    (S.LabelMap.singleton func.S.entry M.empty)

let knownAtOperations definitions returns (func : S.functionDef) =
  let entries = blockFacts definitions returns func in
  S.LabelMap.bindings func.S.blocks
  |> List.filter_map (fun (label, block) ->
      Option.map
        (fun initial ->
          let _, sites =
            List.fold_left
              (fun (known, sites) (id, operation) ->
                let sites = M.add id known sites in
                let known =
                  match tryOperation definitions returns known operation with
                  | Some callable -> M.add id callable known
                  | None -> M.remove id known
                in
                (known, sites))
              (initial, M.empty) block.S.operations
          in
          (label, sites))
        (S.LabelMap.find_opt label entries))
  |> List.to_seq |> S.LabelMap.of_seq

let returnFact definitions returns (func : S.functionDef) =
  let entries = blockFacts definitions returns func in
  let returned =
    S.LabelMap.bindings func.S.blocks
    |> List.filter_map (fun (label, block) ->
        match (S.LabelMap.find_opt label entries, block.S.terminator) with
        | Some known, S.Return atom ->
            Some (tryAtom (evaluateBlock definitions returns known block) atom)
        | _ -> None)
  in
  let params =
    Set.of_list
      (List.map (fun (param : A.typedParam) -> param.A.id) func.S.typedParams)
  in
  match returned with
  | Some first :: rest
    when List.for_all (( = ) (Some first)) rest
         && List.for_all
              (function A.Var id -> Set.mem id params | _ -> true)
              first.captures ->
      Some first
  | _ -> None

let buildReturns definitions =
  let rec solve remaining current =
    if remaining = 0 then current
    else
      let next =
        FunctionIdMap.fold
          (fun facts name func ->
            match returnFact definitions facts func with
            | Some callable -> FunctionIdMap.add name callable facts
            | None -> facts)
          current definitions
      in
      if FunctionIdMap.toList next = FunctionIdMap.toList current then current
      else solve (remaining - 1) next
  in
  solve (addInt (FunctionIdMap.count definitions) 1) FunctionIdMap.empty

let shape (target : S.functionDef) (callable : callable) =
  match callable.convention with
  | StaticFunction ->
      Some
        { values = target.S.typedParams; captureTypes = []; closureId = None }
  | ClosureValue -> (
      match target.S.typedParams with
      | closure :: values -> (
          match closure.A.typ with
          | AST.TTuple (AST.TInt64 :: captureTypes)
            when List.length captureTypes = List.length callable.captures ->
              Some { values; captureTypes; closureId = Some closure.A.id }
          | _ -> None)
      | [] -> None)

let atomUses = ANFEffects.atomUsesTemp
let operationUses = ANFEffects.cexprUsesTemp

let removeIndexes indexes items =
  List.filter_map
    (fun (index, value) ->
      if IntSet.mem index indexes then None else Some value)
    (List.mapi (fun index value -> (index, value)) items)

let terminatorUses id = function
  | S.Return atom -> atomUses id atom
  | S.Jump (_, args) -> List.exists (atomUses id) args
  | S.Branch (condition, _, _) -> atomUses id condition

let targetUsesOnlyCaptures closure count (target : S.functionDef) =
  S.LabelMap.for_all
    (fun _ block ->
      List.for_all
        (fun (_, operation) ->
          match operation with
          | A.TupleGet (A.Var id, index) when id = closure ->
              index >= 1 && index <= count
          | _ -> not (operationUses closure operation))
        block.S.operations
      && not (terminatorUses closure block.S.terminator))
    target.S.blocks

let directCall = function
  | A.Call (name, args) | A.BorrowedCall (name, args) | A.TailCall (name, args)
    ->
      Some (name, args)
  | _ -> None

let indexedArguments lookup args =
  List.filter_map
    (fun (index, atom) ->
      Option.map (fun value -> (index, value)) (lookup atom))
    (List.mapi (fun index atom -> (index, atom)) args)

let helperFits (helper : S.functionDef) =
  addInt (S.LabelMap.cardinal helper.S.blocks) (List.length (operations helper))
  <= maxHelperNodes

(* Follow uses of a particular callable parameter through direct call edges.
   A cycle is safe once every reachable parameter has been inspected, provided
   the callable is eventually invoked and never escapes. *)
let helperUsesOnlyCalls definitions helper index arity =
  let rec visit (seen, invoked, remaining) (helper, index) =
    let positions =
      Option.value ~default:IntSet.empty (FunctionIdMap.tryFind helper seen)
    in
    if IntSet.mem index positions then Some (seen, invoked, remaining)
    else if remaining <= 0 then None
    else
      match FunctionIdMap.tryFind helper definitions with
      | Some func when helperFits func -> (
          match tryItem index func.S.typedParams with
          | None -> None
          | Some parameter ->
              let id = parameter.A.id in
              let scan state (_, operation) =
                Option.bind state (fun (seen, invoked, remaining) ->
                    match operation with
                    | A.ClosureCall (A.Var callee, args)
                    | A.ClosureTailCall (A.Var callee, args)
                      when callee = id ->
                        if
                          List.length args = arity
                          && not (List.exists (atomUses id) args)
                        then Some (seen, true, remaining)
                        else None
                    | operation when not (operationUses id operation) ->
                        Some (seen, invoked, remaining)
                    | operation -> (
                        match directCall operation with
                        | None -> None
                        | Some (callee, args) ->
                            let forwarded =
                              indexedArguments
                                (function
                                  | A.Var value when value = id -> Some ()
                                  | _ -> None)
                                args
                            in
                            if forwarded = [] then None
                            else
                              List.fold_left
                                (fun state (position, ()) ->
                                  Option.bind state (fun state ->
                                      visit state (callee, position)))
                                (Some (seen, invoked, remaining))
                                forwarded))
              in
              S.LabelMap.fold
                (fun _ block state ->
                  if terminatorUses id block.S.terminator then None
                  else List.fold_left scan state block.S.operations)
                func.S.blocks
                (Some
                   ( FunctionIdMap.add helper (IntSet.add index positions) seen,
                     invoked,
                     remaining - 1 )))
      | _ -> None
  in
  match visit (FunctionIdMap.empty, false, maxPairs) (helper, index) with
  | Some (_, invoked, _) -> invoked
  | None -> false

(* Transferring a persistent accumulator through a callback can expose
   destructive reuse. A dictionary update would otherwise copy its trie
   path. A list operation such as prepend may already share its entire tail. *)
let transferBenefit (helper : S.functionDef) result values =
  let state = helper.S.returnType in
  let carries params =
    List.exists (fun (param : A.typedParam) -> param.A.typ = state) params
  in
  if result <> state || not (carries values && carries helper.S.typedParams)
  then `Dispatch
  else
    match state with
    | AST.TDict _ -> `PathCopy
    | AST.TList _ -> `ListState
    | _ -> `Dispatch

let validArgument definitions (helper : S.functionDef) argument =
  match FunctionIdMap.tryFind argument.callable.target definitions with
  | Some target -> (
      match shape target argument.callable with
      | Some shape ->
          let targetOk =
            match shape.closureId with
            | Some id ->
                targetUsesOnlyCaptures id
                  (List.length argument.callable.captures)
                  target
            | None -> true
          in
          let cost =
            addInt
              (S.LabelMap.cardinal target.S.blocks)
              (List.length (operations target))
          in
          (* Larger callbacks pay for themselves when direct calls expose a
             persistent accumulator to ownership analysis. Credit repeated
             dispatch only for a recursive helper carrying that same state. *)
          let profitable =
            if cost <= maxTargetNodes then true
            else
              match transferBenefit helper target.S.returnType shape.values with
              | `PathCopy | `ListState ->
                  let repeats =
                    match tryItem argument.index helper.S.typedParams with
                    | None -> false
                    | Some parameter ->
                        List.exists
                          (fun (_, op) ->
                            match directCall op with
                            | Some (callee, args) when callee = helper.S.id ->
                                tryItem argument.index args
                                = Some (A.Var parameter.A.id)
                            | _ -> false)
                          (operations helper)
                  in
                  let benefit = if repeats then 3 else 2 in
                  cost <= maxTargetNodes * benefit
              | `Dispatch -> false
          in
          profitable && targetOk
          && helperUsesOnlyCalls definitions helper.S.id argument.index
               (List.length shape.values)
      | None -> false)
  | None -> false

let knownArguments definitions known helper args =
  match FunctionIdMap.tryFind helper definitions with
  | None -> []
  | Some helper ->
      List.filter
        (validArgument definitions helper)
        (List.filter_map
           (fun (index, atom) ->
             Option.map
               (fun callable -> { index; callable })
               (tryAtom known atom))
           (List.mapi (fun index atom -> (index, atom)) args))

let key request =
  ( request.helper,
    List.map
      (fun arg -> (arg.index, arg.callable.target, arg.callable.convention))
      request.arguments )

module Keys = Map.Make (struct
  type t = AST.functionId * (int * AST.functionId * convention) list

  let fid left right = AST.compareFunctionId left right

  let rec items left right =
    match (left, right) with
    | [], [] -> 0
    | [], _ -> -1
    | _, [] -> 1
    | (li, lf, lc) :: ls, (ri, rf, rc) :: rs ->
        let order = Int.compare li ri in
        if order <> 0 then order
        else
          let order = fid lf rf in
          if order <> 0 then order
          else
            let order = Stdlib.compare lc rc in
            if order <> 0 then order else items ls rs

  let compare (lf, ls) (rf, rs) =
    let order = fid lf rf in
    if order <> 0 then order else items ls rs
end)

let required definitions id =
  match FunctionIdMap.tryFind id definitions with
  | Some func -> func
  | None -> Crash.crash "Higher-order specialization lost a validated function"

let forwardedArguments lookup args =
  List.map
    (fun (index, argument) -> { argument with index })
    (indexedArguments (function A.Var value -> lookup value | _ -> None) args)

let dependencies definitions request =
  let helper = required definitions request.helper in
  let parameters =
    List.fold_left
      (fun known argument ->
        match tryItem argument.index helper.S.typedParams with
        | Some param -> M.add param.A.id argument known
        | None -> Crash.crash "Higher-order forwarding lost a parameter")
      M.empty request.arguments
  in
  List.filter_map
    (fun (_, operation) ->
      match directCall operation with
      | Some (helper, args) -> (
          match
            forwardedArguments (fun id -> M.find_opt id parameters) args
          with
          | [] -> None
          | arguments -> Some { helper; arguments })
      | None -> None)
    (operations helper)

let knownFor sites label id =
  Option.value ~default:M.empty
    (Option.bind (S.LabelMap.find_opt label sites) (M.find_opt id))

let requestsInFunction definitions returns (func : S.functionDef) =
  let sites = knownAtOperations definitions returns func in
  S.LabelMap.bindings func.S.blocks
  |> List.concat_map (fun (label, block) ->
      List.filter_map
        (fun (id, operation) ->
          match directCall operation with
          | None -> None
          | Some (helper, args) -> (
              match
                knownArguments definitions (knownFor sites label id) helper args
              with
              | [] -> None
              | arguments -> Some { helper; arguments }))
        block.S.operations)

let name definitions id =
  match FunctionIdMap.tryFind id definitions with
  | Some func -> func.S.name
  | None ->
      Crash.crash "Higher-order specialization lost function display metadata"

let targetName definitions id = name definitions id ^ "__captures"

let helperName definitions request =
  name definitions request.helper
  ^ "__known_"
  ^ String.concat "__"
      (List.map
         (fun arg ->
           name definitions arg.callable.target ^ "_" ^ string_of_int arg.index)
         request.arguments)

let newParameters types (func : S.functionDef) =
  let greatest =
    List.fold_left
      (fun largest (param : A.typedParam) ->
        let (A.TempId id) = param.A.id in
        max largest id)
      (M.fold
         (fun (A.TempId id) _ largest -> max largest id)
         func.S.freshValueTypes 4000)
      func.S.typedParams
  in
  List.mapi
    (fun index typ ->
      { A.id = A.TempId (addInt (addInt greatest index) 1); typ })
    types

let appendTypes params (func : S.functionDef) =
  {
    func with
    S.freshValueTypes =
      List.fold_left
        (fun types (param : A.typedParam) -> M.add param.A.id param.A.typ types)
        func.S.freshValueTypes params;
  }

let mapOperations transform (func : S.functionDef) =
  {
    func with
    S.blocks =
      S.LabelMap.map
        (fun block ->
          { block with S.operations = List.map transform block.S.operations })
        func.S.blocks;
  }

let generatedId names name =
  match StringOrder.Map.find_opt name names with
  | Some id -> id
  | None ->
      Crash.crash
        ("Higher-order specialization lost generated name '" ^ name ^ "'")

let cloneTarget definitions names (callable : callable) =
  let original = required definitions callable.target in
  let targetShape =
    match shape original callable with
    | Some value -> value
    | None -> Crash.crash "Higher-order specialization lost target shape"
  in
  let closure =
    match targetShape.closureId with
    | Some id -> id
    | None ->
        Crash.crash "Higher-order specialization expected a closure target"
  in
  let captures = newParameters targetShape.captureTypes original in
  let rewrite (id, operation) =
    ( id,
      match operation with
      | A.TupleGet (A.Var tuple, index) when tuple = closure -> (
          match tryItem (addInt index (-1)) captures with
          | Some param -> A.Atom (A.Var param.A.id)
          | None -> Crash.crash "Higher-order specialization lost a capture")
      | _ -> operation )
  in
  let cloneName = targetName definitions callable.target in
  appendTypes captures
    {
      (mapOperations rewrite original) with
      S.id = generatedId names cloneName;
      name = cloneName;
      typedParams = captures @ targetShape.values;
    }

let cloneHelper definitions names request =
  let original = required definitions request.helper in
  let indexed =
    List.map
      (fun arg ->
        let target = required definitions arg.callable.target in
        let shape =
          match shape target arg.callable with
          | Some value -> value
          | None ->
              Crash.crash "Higher-order specialization lost callable shape"
        in
        (arg, shape.captureTypes))
      request.arguments
  in
  let captures = newParameters (List.concat_map snd indexed) original in
  let _, rewritten =
    List.fold_left
      (fun (remaining, mapped) (arg, types) ->
        let own =
          List.filter_map
            (fun (index, param) ->
              if index < List.length types then Some param else None)
            (List.mapi (fun index param -> (index, param)) remaining)
        in
        let rest =
          List.filter_map
            (fun (index, param) ->
              if index >= List.length types then Some param else None)
            (List.mapi (fun index param -> (index, param)) remaining)
        in
        let param =
          match tryItem arg.index original.S.typedParams with
          | Some value -> value
          | None ->
              Crash.crash "Higher-order specialization lost helper parameter"
        in
        let target =
          match arg.callable.convention with
          | StaticFunction -> arg.callable.target
          | ClosureValue ->
              generatedId names (targetName definitions arg.callable.target)
        in
        let value : rewrittenCallable =
          { target; convention = arg.callable.convention; captures = own }
        in
        (rest, M.add param.A.id (arg, value) mapped))
      (captures, M.empty) indexed
  in
  let cloneName = helperName definitions request in
  let cloneId = generatedId names cloneName in
  let indexes =
    IntSet.of_list (List.map (fun arg -> arg.index) request.arguments)
  in
  let rewrite (id, operation) =
    ( id,
      match operation with
      | A.ClosureCall (A.Var param, args) | A.ClosureTailCall (A.Var param, args)
        -> (
          match M.find_opt param rewritten with
          | None -> operation
          | Some (_, (callable : rewrittenCallable)) -> (
              let captureArgs =
                match callable.convention with
                | ClosureValue ->
                    List.map
                      (fun (param : A.typedParam) -> A.Var param.A.id)
                      callable.captures
                | StaticFunction -> []
              in
              match operation with
              | A.ClosureTailCall _ ->
                  A.TailCall (callable.target, captureArgs @ args)
              | _ -> A.Call (callable.target, captureArgs @ args)))
      | operation -> (
          match directCall operation with
          | None -> operation
          | Some (helper, args) -> (
              let forwarded =
                indexedArguments
                  (function
                    | A.Var value -> M.find_opt value rewritten | _ -> None)
                  args
              in
              match forwarded with
              | [] -> operation
              | _ -> (
                  let arguments =
                    List.map
                      (fun (index, (arg, _)) -> { arg with index })
                      forwarded
                  in
                  let indexes = IntSet.of_list (List.map fst forwarded) in
                  let captureArgs =
                    List.concat_map
                      (fun (_, (_, (callable : rewrittenCallable))) ->
                        List.map
                          (fun (param : A.typedParam) -> A.Var param.A.id)
                          callable.captures)
                      forwarded
                  in
                  let target =
                    generatedId names
                      (helperName definitions { helper; arguments })
                  in
                  let args = removeIndexes indexes args @ captureArgs in
                  match operation with
                  | A.Call _ -> A.Call (target, args)
                  | A.BorrowedCall _ -> A.BorrowedCall (target, args)
                  | A.TailCall _ -> A.TailCall (target, args)
                  | _ ->
                      Crash.crash "Higher-order forwarding lost a direct call"))
          ) )
  in
  appendTypes captures
    {
      (mapOperations rewrite original) with
      S.id = cloneId;
      name = cloneName;
      typedParams = removeIndexes indexes original.S.typedParams @ captures;
    }

(*
   Closure allocations and aliases made dead by routing are removed by the
   following SSA cleanup. Preserve the ownership-visible operation order.
*)
let rewriteKnownCalls definitions returns names requests (func : S.functionDef)
    =
  let sites = knownAtOperations definitions returns func in
  let helpers =
    List.fold_left
      (fun helpers request ->
        DirectCallFacts.FunctionSet.add request.helper helpers)
      DirectCallFacts.FunctionSet.empty requests
  in
  let specialized =
    Keys.of_list
      (List.map
         (fun request ->
           (key request, generatedId names (helperName definitions request)))
         requests)
  in
  let rewritten =
    {
      func with
      S.blocks =
        S.LabelMap.mapi
          (fun label block ->
            {
              block with
              S.operations =
                List.map
                  (fun (id, operation) ->
                    let known = knownFor sites label id in
                    let operation =
                      match directCall operation with
                      | None -> operation
                      | Some (helper, args)
                        when DirectCallFacts.FunctionSet.mem helper helpers -> (
                          let knownArgs =
                            knownArguments definitions known helper args
                          in
                          let request = { helper; arguments = knownArgs } in
                          match Keys.find_opt (key request) specialized with
                          | None -> operation
                          | Some target -> (
                              let indexes =
                                IntSet.of_list
                                  (List.map (fun arg -> arg.index) knownArgs)
                              in
                              let args =
                                removeIndexes indexes args
                                @ List.concat_map
                                    (fun arg -> arg.callable.captures)
                                    knownArgs
                              in
                              match operation with
                              | A.Call _ -> A.Call (target, args)
                              | A.BorrowedCall _ -> A.BorrowedCall (target, args)
                              | A.TailCall _ -> A.TailCall (target, args)
                              | _ -> operation))
                      | Some _ -> operation
                    in
                    (id, operation))
                  block.S.operations;
            })
          func.S.blocks;
    }
  in
  SSADirectCallSpecialization.removeUnusedRematerializedValues
    (FunctionIdMap.map (fun _ func -> func.S.name) definitions)
    rewritten

(*
   Empty request sets still run rewriteKnownCalls for rematerialization cleanup.
   The forward catalog avoids rebuilding global indexes.
*)
let specializeProgramWithExternalFunctionsAndNames reservedIds externals
    functions =
  let definitions =
    FunctionIdMap.ofList
      (List.map
         (fun (func : S.functionDef) -> (func.S.id, func))
         (externals @ functions))
  in
  let returns = buildReturns definitions in
  let seeds =
    List.concat_map (requestsInFunction definitions returns) functions
    |> List.fold_left
         (fun unique request ->
           let k = key request in
           if Keys.mem k unique then unique else Keys.add k request unique)
         Keys.empty
  in
  (* Pay for an entire connected set before routing any calls into it. *)
  let rec add remaining selected = function
    | [] -> Some (remaining, selected)
    | request :: rest ->
        let k = key request in
        let cost = List.length request.arguments in
        if Keys.mem k selected then add remaining selected rest
        else if cost > remaining then None
        else
          add (remaining - cost)
            (Keys.add k request selected)
            (dependencies definitions request @ rest)
  in
  (* Prioritize avoiding a path copy, or a list transfer available with
     one clone. Charging a whole forwarding graph for a cheap list operation
     can displace an entire other traversal. Keep ties deterministic. *)
  let transfersState k request =
    let helper = required definitions request.helper in
    List.exists
      (fun argument ->
        let target = required definitions argument.callable.target in
        match
          transferBenefit helper target.S.returnType target.S.typedParams
        with
        | `PathCopy -> true
        | `ListState ->
            List.for_all
              (fun nested -> key nested = k)
              (dependencies definitions request)
        | `Dispatch -> false)
      request.arguments
  in
  let select seeds state =
    Keys.fold
      (fun _ request ((remaining, retained) as state) ->
        Option.value ~default:state (add remaining retained [ request ]))
      seeds state
  in
  let transfers, other = Keys.partition transfersState seeds in
  let _, requests = select other (select transfers (maxPairs, Keys.empty)) in
  let requests = List.map snd (Keys.bindings requests) in
  let targetNames =
    StringOrder.Set.of_list
      (List.filter_map
         (fun arg ->
           if arg.callable.convention = ClosureValue then
             Some (targetName definitions arg.callable.target)
           else None)
         (List.concat_map (fun request -> request.arguments) requests))
  in
  let helperNames =
    StringOrder.Set.of_list (List.map (helperName definitions) requests)
  in
  let exists name =
    StringOrder.Map.mem name reservedIds
    || FunctionIdMap.exists (fun _ func -> func.S.name = name) definitions
  in
  let usable =
    List.filter
      (fun request ->
        let helper = helperName definitions request in
        let targets =
          List.filter_map
            (fun arg ->
              if arg.callable.convention = ClosureValue then
                Some (targetName definitions arg.callable.target)
              else None)
            request.arguments
        in
        (not (exists helper))
        && (not (StringOrder.Set.mem helper targetNames))
        && List.for_all
             (fun target ->
               (not (exists target))
               && not (StringOrder.Set.mem target helperNames))
             targets)
      requests
  in
  let rec close usable =
    let keys =
      Keys.of_list (List.map (fun request -> (key request, ())) usable)
    in
    let retained =
      List.filter
        (fun request ->
          List.for_all
            (fun dep -> Keys.mem (key dep) keys)
            (dependencies definitions request))
        usable
    in
    if List.length retained = List.length usable then retained
    else close retained
  in
  let usable = close usable in
  let names =
    if requests = [] then StringOrder.Map.empty
    else
      FunctionIdMap.generatedIds
        (StringOrder.Set.to_seq (StringOrder.Set.union targetNames helperNames))
  in
  let _, targets =
    List.fold_left
      (fun (seen, retained) arg ->
        let (callable : callable) = arg.callable in
        if
          callable.convention <> ClosureValue
          || DirectCallFacts.FunctionSet.mem callable.target seen
        then (seen, retained)
        else
          ( DirectCallFacts.FunctionSet.add callable.target seen,
            callable :: retained ))
      (DirectCallFacts.FunctionSet.empty, [])
      (List.concat_map (fun request -> request.arguments) usable)
  in
  let targetCallables = List.rev targets in
  let targets = List.map (cloneTarget definitions names) targetCallables in
  let helpers = List.map (cloneHelper definitions names) usable in
  let rewritten =
    List.map (rewriteKnownCalls definitions returns names usable) functions
  in
  let origins =
    FunctionIdMap.ofList
      (List.map
         (fun (callable : callable) ->
           ( generatedId names (targetName definitions callable.target),
             callable.target ))
         targetCallables
      @ List.map
          (fun request ->
            (generatedId names (helperName definitions request), request.helper))
          usable)
  in
  { functions = targets @ rewritten @ helpers; cloneOrigins = origins }
