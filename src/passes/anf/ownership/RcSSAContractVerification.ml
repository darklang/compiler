(* RcSSAContractVerification.ml - Check lowered SSA signatures and direct calls against ownership contracts. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF

let ( let* ) = Result.bind

let verify ctx (contracts : OwnedIR.callSignature FunctionIdMap.t) functions =
  let managed typ =
    MemoryPlanning.rcShapeNeedsOwnedScopeRelease
      (RcShapePlanning.outerShapeForType ctx typ)
  in
  let parameterMatches typ = function
    | OwnedIR.UnmanagedCallParameter -> not (managed typ)
    | OwnedIR.BorrowedCallParameter | OwnedIR.ConsumedCallParameter
    | OwnedIR.UniqueCallParameter ->
        managed typ
  in
  let resultMatches typ = function
    | OwnedIR.UnmanagedCallResult -> not (managed typ)
    | OwnedIR.BorrowedCallResult _ | OwnedIR.ProducedCallResult
    | OwnedIR.UniqueProducedCallResult ->
        managed typ
  in
  let verifyFunction (func : S.functionDef) (contract : OwnedIR.callSignature) =
    if List.length func.S.typedParams <> List.length contract.OwnedIR.parameters
    then Error ("Ownership contract parameter count changed for " ^ func.S.name)
    else if
      List.exists2
        (fun param ownership -> not (parameterMatches param.A.typ ownership))
        func.S.typedParams contract.OwnedIR.parameters
    then
      Error
        ("Ownership contract parameter representation changed for "
       ^ func.S.name)
    else if not (resultMatches func.S.returnType contract.OwnedIR.result) then
      Error
        ("Ownership contract result representation changed for " ^ func.S.name)
    else
      match contract.OwnedIR.result with
      | OwnedIR.BorrowedCallResult index
        when index < 0 || index >= List.length contract.OwnedIR.parameters ->
          Error
            ("Ownership contract borrowed result index changed for "
           ^ func.S.name)
      | _ -> Ok ()
  in
  let verifyBlock owner (block : S.block) =
    let rec check = function
      | [] -> Ok ()
      | ( _,
          ( A.Call (target, args)
          | A.BorrowedCall (target, args)
          | A.TailCall (target, args) ) )
        :: rest -> (
          match FunctionIdMap.tryFind target contracts with
          | Some contract
            when List.length args <> List.length contract.OwnedIR.parameters ->
              Error ("Ownership call arity changed in " ^ owner)
          | _ -> check rest)
      | _ :: rest -> check rest
    in
    check block.S.operations
  in
  if FunctionIdMap.isEmpty contracts then Ok ()
  else
    List.fold_left
      (fun result (func : S.functionDef) ->
        let* () = result in
        let* () =
          match FunctionIdMap.tryFind func.S.id contracts with
          | Some contract -> verifyFunction func contract
          | None -> Ok ()
        in
        S.LabelMap.fold
          (fun _ block result ->
            let* () = result in
            verifyBlock func.S.name block)
          func.S.blocks (Ok ()))
      (Ok ()) functions

module Set = RcValueFacts.TempSet
module M = RcTypeFacts.TempMap
module O = OwnedIR

(* SSAListPatterns can lower a scalar head borrow after insertion. Recognize
   only its consecutive digit / tree / value loads. No intermediate pointer
   may escape the sequence, even through an alias or a successor argument. *)
let scalarHeadReads (func : S.functionDef) =
  let uses = lazy (SSAOptimization.useCounts func) in
  let once id = M.find_opt id (Lazy.force uses) = Some 1 in
  let scalar id =
    Option.fold ~none:false ~some:EscapeAnalysisFacts.isScalarType
      (M.find_opt id func.S.freshValueTypes)
  in
  let rec scan reads = function
    | (digit, A.ListToRawPtr (A.Var source))
      :: (tree, A.RawGet (A.Var d, A.IntLiteral (A.Int64 16L), None))
      :: (node, A.ListToRawPtr (A.Var t))
      :: (result, A.RawGet (A.Var n, A.IntLiteral (A.Int64 0L), _))
      :: rest
      when digit = d && tree = t && node = n
           && RcSSAConsumingCalls.scalarList func source
           && scalar result && once digit && once tree && once node ->
        scan (Set.add digit reads) rest
    | _ :: rest -> scan reads rest
    | [] -> reads
  in
  S.LabelMap.fold
    (fun _ block reads -> scan reads block.S.operations)
    func.S.blocks Set.empty

(* A block owner is not a general raw pointer. Only recognize the trailing
   count load that guards a matching in-place write on the true edge. *)
let reuseGuards (func : S.functionDef) defs =
  let matches source offset = function
    | ( _,
        A.RecordReuse
          ( ({ A.valueType = AST.TRecord _ | AST.TSum _; _ } as desc),
            _,
            A.Var owner,
            _ ) ) ->
        source = owner
        && offset = Int64.of_int (8 * List.length desc.A.fields)
        && M.find_opt source func.S.freshValueTypes = Some desc.A.valueType
    | _ -> false
  in
  (* Cleanup can follow the test. Follow the SSA operands of the branch
     instead of assuming that the load is penultimate in the block. *)
  S.LabelMap.fold
    (fun _ block reads ->
      match block.S.terminator with
      | S.Branch (A.Var test, yes, _) -> (
          match M.find_opt test defs with
          | Some (A.Prim (A.Eq, A.Var count, A.IntLiteral (A.Int64 1L))) -> (
              match
                (M.find_opt count defs, S.LabelMap.find_opt yes func.S.blocks)
              with
              | ( Some
                    (A.RawGet
                       ( A.Var source,
                         A.IntLiteral (A.Int64 offset),
                         Some AST.TInt64 )),
                  Some arm )
                when M.find_opt count func.S.freshValueTypes = Some AST.TInt64
                     && List.exists (matches source offset) arm.S.operations ->
                  M.add count test reads
              | _ -> reads)
          | _ -> reads)
      | _ -> reads)
    func.S.blocks M.empty

(* Interpret the emitted program independently of demand and liveness. A
   value can hold several units after a retain. The borrowing ABI supplies
   no transferable unit, but keeps its parameters readable. *)
let verifyTransfers ~eligibleTransfer
    (contracts : O.callSignature FunctionIdMap.t) (func : S.functionDef) =
  let error reason =
    Error ("Ownership transfer in " ^ func.S.name ^ ": " ^ reason)
  in
  let types = lazy (RcSSAConsumingCalls.transferTypes func) in
  let values target args =
    match FunctionIdMap.tryFind target contracts with
    | None -> Ok ([], Set.empty)
    | Some signature when List.length args <> List.length signature.O.parameters
      ->
        error "call arity changed"
    | Some signature ->
        List.fold_left2
          (fun state mode arg ->
            let* ((ids, loans) as inputs) = state in
            match (mode, arg) with
            | (O.ConsumedCallParameter | O.UniqueCallParameter), A.Var source
              -> (
                match M.find_opt source (Lazy.force types) with
                | Some typ when eligibleTransfer typ -> Ok (source :: ids, loans)
                | _ -> error "wrong consumed argument type")
            | O.ConsumedCallParameter, A.IntLiteral (A.Int64 0L) -> Ok inputs
            | (O.ConsumedCallParameter | O.UniqueCallParameter), _ ->
                error "missing owned argument"
            | O.BorrowedCallParameter, A.Var source ->
                Ok (ids, Set.add source loans)
            | _ -> Ok inputs)
          (Ok ([], Set.empty))
          signature.O.parameters args
  in
  let parameters =
    List.map (fun (p : A.typedParam) -> p.A.id) func.S.typedParams
  in
  let* incoming, _ =
    values func.S.id (List.map (fun id -> A.Var id) parameters)
  in
  let inputs op =
    match op with
    | A.Call (target, args) | A.TailCall (target, args) -> values target args
    | A.BorrowedCall (target, _) when FunctionIdMap.containsKey target contracts
      ->
        error "borrowed invocation of a consuming entry"
    | _ -> Ok ([], Set.empty)
  in
  let* initial, loans =
    S.LabelMap.fold
      (fun _ b state ->
        List.fold_left
          (fun state (result, op) ->
            let* ids, loans = state in
            let* moved, borrowed = inputs op in
            let ids = List.fold_left (fun ids id -> Set.add id ids) ids moved in
            let loans = Set.union loans borrowed in
            (* A produced collection owes a return or release even if it never
               appears as the input of another consuming call. *)
            match op with
            | (A.Call (target, _) | A.TailCall (target, _))
              when FunctionIdMap.containsKey target contracts
                   && Option.fold ~none:false ~some:eligibleTransfer
                        (M.find_opt result func.S.freshValueTypes) ->
                Ok (Set.add result ids, loans)
            | _ -> Ok (ids, loans))
          state b.S.operations)
      func.S.blocks
      (Ok (Set.of_list incoming, Set.empty))
  in
  if Set.is_empty initial && Set.is_empty loans then Ok ()
  else
    let defs =
      S.LabelMap.fold
        (fun _ b defs ->
          List.fold_left
            (fun defs (id, op) -> M.add id op defs)
            defs b.S.operations)
        func.S.blocks M.empty
    in
    let rec root id =
      match M.find_opt id defs with
      | Some
          ( A.Atom (A.Var source)
          | A.TypedAtom (A.Var source, _)
          | A.RecordReuse (_, _, A.Var source, _) ) ->
          root source
      | _ -> id
    in
    let projection id =
      match M.find_opt id defs with
      | Some (A.RecordGet (_, A.Var parent, _) | A.TupleGet (A.Var parent, _))
        ->
          Some (root parent)
      | _ -> None
    in
    let pairs label args =
      match S.LabelMap.find_opt label func.S.blocks with
      | Some b when List.length b.S.parameters = List.length args ->
          Ok (List.combine b.S.parameters args)
      | _ -> error "missing successor or incorrect block arity"
    in
    (* Close the verification domain over all predecessors, even for an
     incoming reference that never appears at a consuming call itself. *)
    let* edges =
      S.LabelMap.fold
        (fun _ b state ->
          let* all = state in
          match b.S.terminator with
          | S.Jump (label, args) ->
              let* edge = pairs label args in
              Ok (List.rev_append edge all)
          | _ -> Ok all)
        func.S.blocks (Ok [])
    in
    let rec expand known =
      let next =
        List.fold_left
          (fun set ((p : A.typedParam), arg) ->
            match arg with
            | A.Var id when Set.mem p.A.id set || Set.mem (root id) set ->
                Set.add p.A.id (Set.add (root id) set)
            | _ -> set)
          known edges
      in
      if Set.equal known next then next else expand next
    in
    let tracked = expand (Set.map root initial) in
    let borrowed = Set.diff (Set.of_list parameters) (Set.of_list incoming) in
    let rec parents id set =
      match projection id with
      | None -> set
      | Some p -> parents p (Set.add p set)
    in
    let loans = Set.map root loans in
    let lenders = Set.fold parents (Set.union tracked loans) loans in
    let credit id balance =
      M.update id (fun n -> Some (1 + Option.value ~default:0 n)) balance
    in
    let debit balance id =
      match M.find_opt id balance with
      | Some 1 -> Ok (M.remove id balance)
      | Some n -> Ok (M.add id (n - 1) balance)
      | None -> error "transfer without a live owner"
    in
    let spend balance ids =
      List.fold_left
        (fun state id ->
          let* balance = state in
          let id = root id in
          if Set.mem id tracked then debit balance id else Ok balance)
        (Ok balance) ids
    in
    (* A self tail call jumps past the one-time retains in the entry
       block. Each such loop parameter adopts its next argument, even
       when the ordinary call convention borrows that parameter. Only
       charge units already in the transfer domain. *)
    let retained = Set.of_list func.S.entryRetained in
    let spendLoopState balance = function
      | A.TailCall (target, args) when target = func.S.id ->
          if List.length args <> List.length parameters then
            error "self tail call arity changed"
          else
            let moved =
              List.fold_left2
                (fun ids param arg ->
                  match arg with
                  | A.Var src when Set.mem param retained -> src :: ids
                  | _ -> ids)
                [] parameters args
            in
            spend balance moved
      | _ -> Ok balance
    in
    let check (balance, dead) uses =
      let readable id =
        let id = root id in
        (not (Set.mem id tracked))
        || M.mem id balance || Set.mem id borrowed
        || Option.is_some (projection id)
           && Set.disjoint (parents id Set.empty) dead
      in
      if Set.for_all readable uses then Ok ()
      else error "use without a live owner through a value or alias"
    in
    let countReads = lazy (reuseGuards func defs) in
    let headReads = lazy (scalarHeadReads func) in
    let execute state (id, op) =
      let* ((balance, dead) as state) = state in
      let uses = ANFEffects.cexprTempUses op in
      let* () = check state uses in
      let* balance, dead =
        match op with
        | A.RefCountInc (A.Var src, _, _, _) when Set.mem (root src) tracked ->
            Ok (credit (root src) balance, dead)
        | A.RefCountDec (A.Var src, _, _, _)
        | A.RefCountDecString (A.Var src)
        | A.RefCountDecInt (A.Var src)
        | A.RefCountDecBlob (A.Var src) ->
            let* balance = spend balance [ src ] in
            let parent = root src in
            Ok
              ( balance,
                if Set.mem parent lenders then Set.add parent dead else dead )
        | A.Call _ | A.TailCall _ | A.BorrowedCall _ ->
            let* ids, borrowedArgs = inputs op in
            let* balance = spend balance ids in
            (* The callee can release its inputs before it reads the borrowed
               replacement. Check the loan after debiting every consumed unit. *)
            let rec live id =
              M.mem id balance || Set.mem id borrowed
              || (not (Set.mem id dead))
                 &&
                 match projection id with
                 | Some parent -> live parent
                 | None -> not (Set.mem id tracked)
            in
            if Set.for_all (fun id -> live (root id)) borrowedArgs then
              let* balance = spendLoopState balance op in
              Ok (balance, dead)
            else error "borrowed argument without a live owner"
        | A.TupleAlloc fields
        | A.ClosureAlloc (_, fields)
        | A.RecordAlloc (_, fields)
        | A.RecordClone (_, _, fields)
        | A.RecordReuse (_, _, _, fields) ->
            let* balance =
              spend balance
                (List.filter_map
                   (function A.Var v -> Some v | _ -> None)
                   fields)
            in
            Ok (balance, dead)
        | A.Atom _ | A.TypedAtom _ | A.RecordGet _ | A.TupleGet _ | A.Print _ ->
            Ok state
        | A.Prim _ when RcSSAConsumingCalls.scalarListTest func op -> Ok state
        | _ when Set.disjoint (Set.map root uses) tracked -> Ok state
        | A.Prim (A.BitAnd, A.Var source, A.IntLiteral (A.Int64 7L))
          when RcSSAConsumingCalls.scalarList func source ->
            Ok state
        | A.RawGet _ when M.mem id (Lazy.force countReads) -> Ok state
        | A.ListToRawPtr _ when Set.mem id (Lazy.force headReads) -> Ok state
        | _ -> error "unsupported escape of a transferred unit"
      in
      let dead = Set.remove id dead in
      if Set.mem id tracked then
        match op with
        | A.Call _ | A.TailCall _ | A.TupleAlloc _ | A.RecordAlloc _
        | A.RecordClone _ ->
            Ok (credit id balance, dead)
        | A.RecordGet _ | A.TupleGet _ -> Ok (balance, dead)
        | _ -> error "transfer requires an owned definition"
      else Ok (balance, dead)
    in
    let rec walk visited = function
      | [] -> Ok ()
      | (label, (balance, dead)) :: rest -> (
          let* state =
            match S.LabelMap.find_opt label visited with
            | Some (previous, _) when not (M.equal Int.equal previous balance)
              ->
                error "predecessors disagree on ownership"
            | Some (_, seen) when Set.subset dead seen -> Ok None
            | Some (_, seen) -> Ok (Some (balance, Set.union dead seen))
            | None -> Ok (Some (balance, dead))
          in
          match state with
          | None -> walk visited rest
          | Some entry -> (
              let visited = S.LabelMap.add label entry visited in
              let* block =
                match S.LabelMap.find_opt label func.S.blocks with
                | None -> error "missing successor"
                | Some block -> Ok block
              in
              let* ((balance, dead) as state) =
                List.fold_left execute (Ok entry) block.S.operations
              in
              match block.S.terminator with
              | S.Return value -> (
                  let* () =
                    check state (ANFEffects.addAtomUse value Set.empty)
                  in
                  let* remaining =
                    match value with
                    | A.Var source -> spend balance [ source ]
                    | _ -> Ok balance
                  in
                  match M.min_binding_opt remaining with
                  | None -> walk visited rest
                  | Some (A.TempId value, _) ->
                      let (S.Label index) = label in
                      error
                        (Printf.sprintf
                           "undischarged unit at return in block%d for t%d"
                           index value))
              | S.Branch (condition, yes, no) ->
                  let* () =
                    check state (ANFEffects.addAtomUse condition Set.empty)
                  in
                  walk visited ((yes, state) :: (no, state) :: rest)
              | S.Jump (target, args) ->
                  let* edge = pairs target args in
                  let* () =
                    check state
                      (List.fold_right ANFEffects.addAtomUse args Set.empty)
                  in
                  (* Parallel assignment: debit all old names before crediting
                 any new name. A swap cannot satisfy its own second input. *)
                  let* balance =
                    spend balance
                      (List.filter_map
                         (function A.Var src -> Some src | _ -> None)
                         args)
                  in
                  let balance =
                    List.fold_left
                      (fun balance ((p : A.typedParam), _) ->
                        if Set.mem p.A.id tracked then credit p.A.id balance
                        else balance)
                      balance edge
                  in
                  walk visited ((target, (balance, dead)) :: rest)))
    in
    walk S.LabelMap.empty
      [ (func.S.entry, (List.fold_right credit incoming M.empty, Set.empty)) ]

let verifyAllTransfers ~eligibleTransfer contracts functions =
  let* () = RcSSABorrowedCalls.verify contracts functions in
  if FunctionIdMap.isEmpty contracts then Ok ()
  else
    List.fold_left
      (fun result func ->
        let* () = result in
        verifyTransfers ~eligibleTransfer contracts func)
      (Ok ()) functions
