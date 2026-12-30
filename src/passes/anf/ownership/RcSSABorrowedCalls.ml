(* RcSSABorrowedCalls.ml - Borrow a projected list for a scalar read without
   changing the public or separately compiled calling convention. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module F = FunctionIdMap
module M = RcTypeFacts.TempMap
module Set = RcValueFacts.TempSet
module L = RcSSAValueLiveness
module Calls = RcSSAConsumingCalls

(* No instruction in a reader can create an owned unit. Thus every returned
   list, including one selected at a join, borrows from the inputs. Keep the
   entire set of possible lenders live. No per-path owner tag is needed. *)
let reader validCall (func : S.functionDef) =
  let types = func.S.freshValueTypes in
  let typed typ = function
    | A.Var id -> M.find_opt id types = Some typ
    | _ -> false
  in
  let operation (id, op) =
    match op with
    | A.Atom value ->
        Option.fold ~none:false
          ~some:(fun typ -> typed typ value)
          (M.find_opt id types)
    | A.RecordGet _ | A.TupleGet _ ->
        Option.fold ~none:false
          ~some:(fun (_, typ) -> M.find_opt id types = Some typ)
          (RcTypeFacts.fixedField types op)
    | A.TypedAtom (A.Var src, typ) ->
        M.find_opt src func.S.freshValueTypes = Some typ
        && M.find_opt id func.S.freshValueTypes = Some typ
    | A.Call (target, args)
    | A.BorrowedCall (target, args)
    | A.TailCall (target, args) ->
        validCall op target args
    | _ -> false
  in
  (match func.S.returnType with AST.TList _ -> true | _ -> false)
  && func.S.entryRetained = []
  && S.LabelMap.for_all
       (fun _ block ->
         List.for_all operation block.S.operations
         &&
         match block.S.terminator with
         | S.Return value -> typed func.S.returnType value
         | S.Jump (label, args) -> (
             match S.LabelMap.find_opt label func.S.blocks with
             | Some b when List.length args = List.length b.S.parameters ->
                 List.for_all2 (fun p -> typed p.A.typ) b.S.parameters args
             | _ -> false)
         | S.Branch _ -> true)
       func.S.blocks

let matching readers target args =
  match F.tryFind target readers with
  | Some (f : S.functionDef) -> List.length args = List.length f.S.typedParams
  | None -> false

let candidates ctx functions =
  let candidate (readers, budget) (func : S.functionDef) =
    let lender p =
      Calls.listType ctx p.A.typ || Calls.projectionOwnerType ctx p.A.typ
    in
    if
      budget <= 0
      || (not (Calls.listType ctx func.S.returnType))
      || (not (List.exists lender func.S.typedParams))
      || not
           (List.for_all
              (fun p -> EscapeAnalysisFacts.isScalarType p.A.typ || lender p)
              func.S.typedParams)
    then (readers, budget)
    else
      let size =
        S.LabelMap.fold
          (fun _ b n -> n + 1 + List.length b.S.operations)
          func.S.blocks 0
      in
      if
        size > min 64 budget
        || not
             (reader
                (fun op _ _ -> match op with A.Call _ -> true | _ -> false)
                func)
      then (readers, budget)
      else (F.add func.S.id func readers, budget - size)
  in
  (* Reject an entire forwarding chain if even one exit might produce an
     owned result. A recursive cycle may forward a loan but cannot create one. *)
  let rec settle readers =
    let next = F.filter (fun _ -> reader (fun _ -> matching readers)) readers in
    if F.count readers = F.count next then next else settle next
  in
  settle (fst (List.fold_left candidate (F.empty, 1024) functions))

let workerName (func : S.functionDef) = func.S.name ^ "$borrow"
let workerId func = AST.generatedFunctionId (workerName func)

let worker readers (func : S.functionDef) =
  let rewrite = function
    | id, A.Call (callee, args) -> (
        match F.tryFind callee readers with
        | Some target -> (id, A.BorrowedCall (workerId target, args))
        | None -> Crash.crash "Unknown forwarded projection")
    | binding -> binding
  in
  {
    func with
    S.id = workerId func;
    name = workerName func;
    returnOwnership = A.BorrowedReturn;
    blocks =
      S.LabelMap.map
        (fun b -> { b with S.operations = List.map rewrite b.S.operations })
        func.S.blocks;
  }

let scalarRead contracts (func : S.functionDef) source (id, op) =
  match op with
  | A.Call (target, [ A.Var arg ]) | A.TailCall (target, [ A.Var arg ]) ->
      arg = source && target <> func.S.id
      && (not (F.containsKey target contracts))
      && Option.fold ~none:false ~some:EscapeAnalysisFacts.isScalarType
           (M.find_opt id func.S.freshValueTypes)
  | _ -> false

let specialize ctx contracts originals inserted =
  let readers = candidates ctx originals in
  if F.isEmpty readers then inserted
  else
    let knownRead (func : S.functionDef) source (id, op) =
      scalarRead contracts func source (id, op)
      &&
      match op with
      | A.Call (target, _) -> (
          match F.tryFind target ctx.RcTypeFacts.funcReg with
          | Some (_, AST.TFunction ([ (AST.TList _ as input) ], output)) ->
              M.find_opt source func.S.freshValueTypes = Some input
              && M.find_opt id func.S.freshValueTypes = Some output
          | _ -> false)
      | _ -> false
    in
    (* In the emitted code the scalar read must be adjacent, with no
       intervening release of any possible lender. An escaping result or
       a consuming argument retains the ordinary owned result. *)
    let rewrite (func : S.functionDef) =
      let rec visit rev = function
        | ((id, A.Call (target, args)) as original)
          :: (read
              :: (_, A.RefCountDec (A.Var src, _, MemoryModel.TaggedList, _))
              :: rest as tail)
          when id = src -> (
            match F.tryFind target readers with
            | Some callee when knownRead func id read ->
                visit
                  (read :: (id, A.BorrowedCall (workerId callee, args)) :: rev)
                  rest
            | _ -> visit (original :: rev) tail)
        | op :: rest -> visit (op :: rev) rest
        | [] -> List.rev rev
      in
      {
        func with
        S.blocks =
          S.LabelMap.map
            (fun b -> { b with S.operations = visit [] b.S.operations })
            func.S.blocks;
      }
    in
    let program = List.map rewrite inserted in
    let workers = List.map (worker readers) (List.of_seq (F.values readers)) in
    let roots = SSACallGraph.referencesFromFunctions program in
    let needed =
      CallGraphReachability.findReachable (SSACallGraph.build workers) roots
    in
    program
    @ List.filter
        (fun f -> SpecializationIdentity.FunctionSet.mem f.S.id needed)
        workers

let verify contracts functions =
  let readers =
    List.fold_left
      (fun map (f : S.functionDef) ->
        if f.S.returnOwnership = A.BorrowedReturn then F.add f.S.id f map
        else map)
      F.empty functions
  in
  let check (func : S.functionDef) =
    if func.S.returnOwnership = A.BorrowedReturn then
      reader
        (fun op target args ->
          match op with
          | A.BorrowedCall _ | A.TailCall _ -> matching readers target args
          | _ -> false)
        func
    else
      let live = lazy (L.analyze func) in
      let rec calls = function
        | (id, A.BorrowedCall (target, args)) :: ((used, _) as read) :: rest
          when F.containsKey target readers ->
            matching readers target args
            && scalarRead contracts func id read
            && Option.fold ~none:false
                 ~some:(fun after -> not (Set.mem id after))
                 (M.find_opt used (Lazy.force live).L.afterDefinition)
            && calls rest
        | ( _,
            ( A.Call (target, _)
            | A.BorrowedCall (target, _)
            | A.TailCall (target, _) ) )
          :: _
          when F.containsKey target readers ->
            false
        | _ :: rest -> calls rest
        | [] -> true
      in
      S.LabelMap.for_all (fun _ b -> calls b.S.operations) func.S.blocks
  in
  if F.isEmpty readers then Ok ()
  else
    match List.find_opt (fun func -> not (check func)) functions with
    | Some f -> Error ("Invalid projected result loan in " ^ f.S.name)
    | None -> Ok ()
