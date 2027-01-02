(* SSATraversal.ml - Shared single-consumer and callback proofs for SSA fusion. *)
[@@@warning "-4"]

module S = SSAANF
module A = ANF
module M = ANFConstants.TempMap

(* Counts record distinct users. A second occurrence in the consumer itself
   (for example a fold initialized with its input) also keeps the list live. *)
let producer (func : S.functionDef) =
  let uses = SSAOptimization.useCounts func in
  let definitions =
    S.LabelMap.fold
      (fun _ block defs ->
        List.fold_left
          (fun defs (id, op) -> M.add id op defs)
          defs block.S.operations)
      func.S.blocks M.empty
  in
  fun accept values siblings ->
    let rec follow removed = function
      | A.Var id as value
        when M.find_opt id uses = Some 1 && not (List.mem value siblings) -> (
          match M.find_opt id definitions with
          | Some (A.Atom alias | A.TypedAtom (alias, _)) ->
              follow (id :: removed) alias
          | Some operation ->
              Option.map (fun x -> (x, id :: removed)) (accept operation)
          | None -> None)
      | _ -> None
    in
    follow [] values

(* A direct wrapper with no other operations has exactly the effects of the
   primitive. Each consumer still decides which primitives are legal. *)
let expandPrimitive definitions operation =
  let ( let* ) = Option.bind in
  let expand target args =
    let* (func : S.functionDef) = FunctionIdMap.tryFind target definitions in
    let* block = S.LabelMap.find_opt func.S.entry func.S.blocks in
    match (block.S.operations, block.S.terminator) with
    | [ (id, (A.Prim _ as prim)) ], S.Return (A.Var result)
      when result = id && block.S.parameters = []
           && S.LabelMap.cardinal func.S.blocks = 1
           && List.length func.S.typedParams = List.length args ->
        let subst =
          List.fold_left2
            (fun map (param : A.typedParam) value -> M.add param.A.id value map)
            M.empty func.S.typedParams args
        in
        Some (ANFSubstitution.substCExpr subst prim)
    | _ -> None
  in
  match operation with
  | A.Call (target, args)
  | A.BorrowedCall (target, args)
  | A.TailCall (target, args) ->
      Option.value ~default:operation (expand target args)
  | _ -> operation

type edits = (A.tempId * A.cExpr) list M.t

(* An empty replacement eliminates a binding. Nonempty replacements keep
   its result identity, possibly preceded by freshly typed intermediates. *)
let rewriteBlock edits (block : S.block) =
  if M.is_empty edits then block
  else
    let operations =
      List.concat_map
        (fun ((id, _) as original) ->
          match M.find_opt id edits with
          | None -> [ original ]
          | Some replacements -> replacements)
        block.S.operations
    in
    { block with S.operations }

let rewriteTypes edits types =
  M.fold
    (fun id replacements types ->
      if replacements = [] then M.remove id types else types)
    edits types
