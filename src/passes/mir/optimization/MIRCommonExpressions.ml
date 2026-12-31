(* MIRCommonExpressions.ml - Reuse and path-complete scalar expressions under effect constraints. *)
[@@@warning "-4"]

open MIR
module S = MIRGraphAnalysis
module T = MIRLoopTopology
module F = MIROptimizationFacts

(*
   Common Subexpression Elimination (CSE)
   Detect identical computations and replace with reference to first result
   Expression key for CSE - represents a pure computation
*)
type exprKey =
  | BinExpr of binOp * operand * operand * AST.semanticType
  | UnaryExpr of unaryOp * operand
  | ScalarHeapLoadExpr of vReg * int * AST.semanticType
  | DirectCallExpr of AST.functionId * operand list * AST.semanticType

let compareOperand left right =
  let tag = function
    | Int64Const _ -> 0
    | BoolConst _ -> 1
    | FloatSymbol _ -> 2
    | StringSymbol _ -> 3
    | Register _ -> 4
    | FuncAddr _ -> 5
  in
  match (left, right) with
  | Int64Const a, Int64Const b -> Int64.compare a b
  | BoolConst a, BoolConst b -> Bool.compare a b
  | FloatSymbol a, FloatSymbol b ->
      (* Pure calls may inspect the sign bit or NaN payload. *)
      Int64.compare (Int64.bits_of_float a) (Int64.bits_of_float b)
  | StringSymbol a, StringSymbol b -> StringOrder.compare a b
  | Register (VReg a), Register (VReg b) -> Int.compare a b
  | FuncAddr a, FuncAddr b ->
      AST.compareFunctionId a b
  | _ -> Int.compare (tag left) (tag right)

let chain comparisons =
  let rec first = function
    | [] -> 0
    | value :: rest -> if value = 0 then first rest else value
  in
  first comparisons

let rec compareOperands left right =
  match (left, right) with
  | [], [] -> 0
  | [], _ -> -1
  | _, [] -> 1
  | a :: aa, b :: bb ->
      let order = compareOperand a b in
      if order = 0 then compareOperands aa bb else order

let compareKey left right =
  let tag = function
    | BinExpr _ -> 0
    | UnaryExpr _ -> 1
    | ScalarHeapLoadExpr _ -> 2
    | DirectCallExpr _ -> 3
  in
  match (left, right) with
  | BinExpr (op, a, b, typ), BinExpr (op', a', b', typ') ->
      chain
        [
          Stdlib.compare op op';
          compareOperand a a';
          compareOperand b b';
          AST.compareSemanticType typ typ';
        ]
  | UnaryExpr (op, a), UnaryExpr (op', a') ->
      chain [ Stdlib.compare op op'; compareOperand a a' ]
  | ( ScalarHeapLoadExpr (VReg a, offset, typ),
      ScalarHeapLoadExpr (VReg b, offset', typ') ) ->
      chain
        [
          Int.compare a b;
          Int.compare offset offset';
          AST.compareSemanticType typ typ';
        ]
  | DirectCallExpr (fn, args, typ), DirectCallExpr (fn', args', typ') ->
      chain
        [
          AST.compareFunctionId fn fn';
          compareOperands args args';
          AST.compareSemanticType typ typ';
        ]
  | _ -> Int.compare (tag left) (tag right)

module ExprMap = Map.Make (struct
  type t = exprKey

  let compare = compareKey
end)

type exprAvailability = {
  arithmetic : vReg ExprMap.t;
  scalarHeapLoads : vReg ExprMap.t;
  directCalls : vReg ExprMap.t;
}

let emptyExprAvailability =
  {
    arithmetic = ExprMap.empty;
    scalarHeapLoads = ExprMap.empty;
    directCalls = ExprMap.empty;
  }

let tryFindAvailable key available =
  ExprMap.find_opt key
    (match key with
    | BinExpr _ | UnaryExpr _ -> available.arithmetic
    | ScalarHeapLoadExpr _ -> available.scalarHeapLoads
    | DirectCallExpr _ -> available.directCalls)

let addAvailable key dest available =
  match key with
  | BinExpr _ | UnaryExpr _ ->
      { available with arithmetic = ExprMap.add key dest available.arithmetic }
  | ScalarHeapLoadExpr _ ->
      {
        available with
        scalarHeapLoads = ExprMap.add key dest available.scalarHeapLoads;
      }
  | DirectCallExpr _ ->
      {
        available with
        directCalls = ExprMap.add key dest available.directCalls;
      }

(*
   Check if a binary operation is commutative (order of operands doesn't matter)
*)
let isCommutative = function
  | Add | Mul | And | Or | Eq | Neq | BitAnd | BitOr | BitXor -> true
  | Sub | Div | Mod | Lt | Gt | Lte | Gte | Shl | Shr -> false

(*
   Normalize operand order for commutative operations (for consistent hashing)
   Use structural comparison to ensure consistent ordering
*)
let normalizeOperands op left right =
  if isCommutative op && compareOperand left right > 0 then (right, left)
  else (left, right)

(*
   Build expression key for a BinOp
*)
let makeBinExprKey op left right typ =
  let a, b = normalizeOperands op left right in
  BinExpr (op, a, b, typ)

(*
   Build expression key for a UnaryOp
*)
let makeUnaryExprKey op src = UnaryExpr (op, src)

(*
   Build an availability key for an exact typed scalar heap load.
*)
let makeScalarHeapLoadExprKey addr offset typ =
  ScalarHeapLoadExpr (addr, offset, typ)

let isCrossBlockCSEType = function
  | AST.TInt64 | AST.TInt32 | AST.TInt16 | AST.TInt8 | AST.TUInt64 | AST.TUInt32
  | AST.TUInt16 | AST.TUInt8 | AST.TFloat64 | AST.TBool | AST.TChar
  | AST.TDateTime ->
      true
  | _ -> false

(*
   Calls, memory operations, and ownership operations invalidate heap-load
   availability without discarding independent arithmetic expression keys.
*)
let clearScalarHeapLoadAvailability available =
  { available with scalarHeapLoads = ExprMap.empty }

let clearDirectCallAvailability available =
  { available with directCalls = ExprMap.empty }

let clearHeapLoadAndDirectCallAvailability available =
  {
    available with
    scalarHeapLoads = ExprMap.empty;
    directCalls = ExprMap.empty;
  }

type partialRedundancyCandidate = {
  block : label;
  dest : vReg;
  instr : instr;
  valueType : AST.semanticType option;
}

let tryPartialRedundancyCandidate block = function
  | BinOp (dest, op, _, _, typ) as instr
    when isCrossBlockCSEType typ && op <> Div && op <> Mod ->
      let resultType =
        match op with
        | Eq | Neq | Lt | Gt | Lte | Gte | And | Or -> AST.TBool
        | _ -> typ
      in
      Some { block; dest; instr; valueType = Some resultType }
  | UnaryOp (dest, op, _) as instr ->
      let valueType = if op = Not then Some AST.TBool else None in
      Some { block; dest; instr; valueType }
  | _ -> None

let replaceInstrWithPhi candidate sources block =
  let rec split reversed = function
    | (Phi _ as phi) :: rest -> split (phi :: reversed) rest
    | remaining -> (List.rev reversed, remaining)
  in
  let phis, remaining = split [] block.instrs in
  let remaining =
    List.filter
      (function
        | BinOp (dest, _, _, _, _) | UnaryOp (dest, _, _) ->
            dest <> candidate.dest
        | _ -> true)
      remaining
  in
  {
    block with
    instrs =
      phis @ [ Phi (candidate.dest, sources, candidate.valueType) ] @ remaining;
  }

let withDest dest = function
  | BinOp (_, op, a, b, typ) -> BinOp (dest, op, a, b, typ)
  | UnaryOp (_, op, a) -> UnaryOp (dest, op, a)
  | _ -> Crash.crash "MIR PRE: candidate is not an arithmetic expression"

let labelText (Label name) = name
let nextInt value = Int32.to_int (Int32.add (Int32.of_int value) 1l)

(* Translate each phi operand once. A backedge can carry a different phi's
   current value, and phi sources are simultaneous, not a series of copies. *)
let translateCandidate copies definitions predecessor candidate =
  let read value =
    match value with
    | Register reg -> (
        match VRegMap.find_opt reg definitions with
        | None -> Some value
        | Some (Phi (_, sources, _)) ->
            Option.map
              (fun (operand, _) ->
                MIRCopyPropagation.propagateCopyOperand (Lazy.force copies)
                  operand)
              (List.find_opt (fun (_, source) -> source = predecessor) sources)
        | Some _ -> None)
    | _ -> Some value
  in
  let ( let* ) = Option.bind in
  match candidate.instr with
  | BinOp (dest, op, a, b, typ) ->
      let normalize = function
        | Int64Const bits when typ = AST.TFloat64 ->
            FloatSymbol (Int64.float_of_bits bits)
        | operand -> operand
      in
      let* left = Option.map normalize (read a) in
      let* right = Option.map normalize (read b) in
      Some (makeBinExprKey op left right typ, BinOp (dest, op, left, right, typ))
  | UnaryOp (dest, op, a) ->
      let* value = read a in
      Some (makeUnaryExprKey op value, UnaryOp (dest, op, value))
  | _ -> Crash.crash "MIR PRE: candidate is not an arithmetic expression"

let edgeLabel blocks join =
  let rec choose index =
    let label = Label (labelText join ^ "_pre_" ^ string_of_int index) in
    if LabelMap.mem label blocks then choose (index + 1) else label
  in
  choose 0

(* Complete a partially available scalar expression only on edges reaching
   its join. Splitting a conditional edge changes predecessor identities, so
   resume from the resulting CFG on the next optimization iteration. *)
let applyPartialRedundancyElimination exitAvailability (cfg : cfg) =
  let predecessors = S.buildPredecessors cfg in
  let candidates =
    LabelMap.bindings cfg.blocks
    |> List.concat_map (fun (label, block) ->
        List.filter_map (tryPartialRedundancyCandidate label) block.instrs)
  in
  let copies =
    lazy
      (MIRCopyPropagation.resolveCopyMap (MIRCopyPropagation.buildCopyMap cfg))
  in
  let maximum =
    LabelMap.fold
      (fun _ block maximum ->
        VRegSet.fold
          (fun (VReg id) maximum -> max id maximum)
          (VRegSet.union (S.getBlockDefs block) (S.getBlockUses block))
          maximum)
      cfg.blocks (-1)
  in
  let find label blocks =
    match LabelMap.find_opt label blocks with
    | Some block -> block
    | None ->
        Crash.crash ("MIR PRE: missing predecessor or join " ^ labelText label)
  in
  let rec apply remaining blocks availability nextRegId changed =
    match remaining with
    | [] -> (blocks, changed)
    | candidate :: rest ->
        let join = candidate.block in
        let block = find join blocks in
        let incoming =
          Option.value ~default:[] (LabelMap.find_opt join predecessors)
          |> List.sort_uniq compare
        in
        if List.length incoming < 2 then
          apply rest blocks availability nextRegId changed
        else
          let definitions =
            List.fold_left
              (fun defs instruction ->
                match F.getInstrDest instruction with
                | Some dest -> VRegMap.add dest instruction defs
                | None -> defs)
              VRegMap.empty block.instrs
          in
          let paths =
            List.filter_map
              (fun predecessor ->
                Option.map
                  (fun (key, instruction) ->
                    let value =
                      Option.bind
                        (LabelMap.find_opt predecessor availability)
                        (tryFindAvailable key)
                    in
                    (predecessor, key, instruction, value))
                  (translateCandidate copies definitions predecessor candidate))
              incoming
          in
          (* A split adds a jump on that path. Without profile data, require
             more reused paths than new jumps before splitting edges. *)
          let savings =
            List.fold_left
              (fun savings (predecessor, _, _, value) ->
                match value with
                | Some _ -> savings + 1
                | None -> (
                    match (find predecessor blocks).terminator with
                    | Branch _ -> savings - 1
                    | _ -> savings))
              0 paths
          in
          if List.length paths <> List.length incoming || savings <= 0 then
            apply rest blocks availability nextRegId changed
          else
            let blocks, availability, fresh, sources, redirected =
              List.fold_left
                (fun (blocks, availability, fresh, sources, redirected)
                     (predecessor, key, instruction, value) ->
                  match value with
                  | Some reg ->
                      ( blocks,
                        availability,
                        fresh,
                        (Register reg, predecessor) :: sources,
                        redirected )
                  | None ->
                      let dest = VReg fresh in
                      let instruction = withDest dest instruction in
                      let from = find predecessor blocks in
                      let blocks, insertion, redirected =
                        match from.terminator with
                        | Jump target when target = join ->
                            ( LabelMap.add predecessor
                                {
                                  from with
                                  instrs = from.instrs @ [ instruction ];
                                }
                                blocks,
                              predecessor,
                              redirected )
                        | Branch (condition, yes, no)
                          when yes = join || no = join ->
                            let edge = edgeLabel blocks join in
                            let target label =
                              if label = join then edge else label
                            in
                            let from =
                              {
                                from with
                                terminator =
                                  Branch (condition, target yes, target no);
                              }
                            in
                            let edgeBlock =
                              {
                                label = edge;
                                instrs = [ instruction ];
                                terminator = Jump join;
                              }
                            in
                            ( blocks
                              |> LabelMap.add predecessor from
                              |> LabelMap.add edge edgeBlock,
                              edge,
                              LabelMap.add predecessor edge redirected )
                        | _ -> Crash.crash "MIR PRE: stale incoming edge"
                      in
                      let available =
                        addAvailable key dest
                          (Option.value ~default:emptyExprAvailability
                             (LabelMap.find_opt predecessor availability))
                      in
                      ( blocks,
                        LabelMap.add insertion available availability,
                        nextInt fresh,
                        (Register dest, insertion) :: sources,
                        redirected ))
                (blocks, availability, nextRegId, [], LabelMap.empty)
                paths
            in
            let block = find join blocks in
            let instrs =
              List.map
                (function
                  | Phi (dest, sources, typ) ->
                      let sources =
                        List.map
                          (fun (value, label) ->
                            ( value,
                              Option.value ~default:label
                                (LabelMap.find_opt label redirected) ))
                          sources
                      in
                      Phi (dest, sources, typ)
                  | instruction -> instruction)
                block.instrs
            in
            let block =
              replaceInstrWithPhi candidate (List.rev sources)
                { block with instrs }
            in
            let blocks = LabelMap.add join block blocks in
            if LabelMap.is_empty redirected then
              apply rest blocks availability fresh true
            else (blocks, true)
  in
  let blocks, changed =
    apply candidates cfg.blocks exitAvailability (nextInt maximum) false
  in
  ({ cfg with blocks }, changed)

(*
   Apply CSE and PRE to a CFG, carrying available expressions into dominated
   blocks and completing safe expressions at joins.
   Unknown and non-scalar values can carry ownership edges;
   do not make earlier scalar loads available past them.
   Exact callee, operand, and scalar-result identity plus
   the whole-program effect proof make reuse safe.
   Keep only the current call available across a call
   boundary; independent arithmetic and safe loads remain.
   Unproven calls may affect memory and observable state.
   A previously computed raw address can outlive its managed
   owner if reuse removes the later use that kept it alive.
   Pure scalar instructions cannot affect memory, so exact
   scalar loads remain reusable locally. Preserve the bounded
   direct-call and cross-block live-range policy.
   Do not extend a new cross-block live range across calls,
   allocations, memory operations, or other runtime lowering.
   Local CSE remains available through exprMap.
   Each child receives expressions available from its dominators. Availability
   is cleared by the barriers above, and the same immutable map is passed to
   siblings so expressions never flow between non-dominating paths.
   Dominators are undefined for unreachable blocks. Retain local CSE there so
   this transformation remains complete when invoked independently.
*)
let applyCSEWithEffectFreeCallsAndTopology existingTopology effectFreeFunctions
    (cfg : cfg) =
  let optimizeBlock available block =
    let instrs, _, exported, changed =
      List.fold_left
        (fun (instrs, exprMap, exported, changed) instr ->
          let retain exprMap exported =
            (instr :: instrs, exprMap, exported, changed)
          in
          let reuse dest typ previous exprMap =
            ( Mov (dest, Register previous, typ) :: instrs,
              exprMap,
              exported,
              true )
          in
          match instr with
          | BinOp (dest, op, left, right, typ) -> (
              let key = makeBinExprKey op left right typ in
              let available =
                if isCrossBlockCSEType typ then exprMap
                else clearScalarHeapLoadAvailability exprMap
              in
              match tryFindAvailable key available with
              | Some previous -> reuse dest None previous available
              | None ->
                  retain
                    (addAvailable key dest available)
                    (if isCrossBlockCSEType typ then
                       addAvailable key dest exported
                     else emptyExprAvailability))
          | UnaryOp (dest, op, src) -> (
              let key = makeUnaryExprKey op src in
              match tryFindAvailable key exprMap with
              | Some previous -> reuse dest None previous exprMap
              | None ->
                  retain
                    (addAvailable key dest exprMap)
                    (addAvailable key dest exported))
          | HeapLoad (dest, addr, offset, Some typ) when isCrossBlockCSEType typ
            -> (
              let key = makeScalarHeapLoadExprKey addr offset typ in
              match tryFindAvailable key exprMap with
              | Some previous -> reuse dest (Some typ) previous exprMap
              | None ->
                  retain
                    (addAvailable key dest exprMap)
                    (addAvailable key dest exported))
          | HeapLoad _ ->
              retain
                (clearScalarHeapLoadAvailability exprMap)
                emptyExprAvailability
          | Call (dest, fn, args, _, typ)
            when SpecializationIdentity.FunctionSet.mem fn effectFreeFunctions
                 && isCrossBlockCSEType typ -> (
              let key = DirectCallExpr (fn, args, typ) in
              match tryFindAvailable key exprMap with
              | Some previous -> reuse dest (Some typ) previous exprMap
              | None ->
                  retain
                    (addAvailable key dest
                       (clearDirectCallAvailability exprMap))
                    (addAvailable key dest
                       (clearDirectCallAvailability exported)))
          | Call _ ->
              retain
                (clearHeapLoadAndDirectCallAvailability exprMap)
                emptyExprAvailability
          | RecycleFixedBlock _ | RefCountDec _ | RefCountDecString _ | RefCountDecBlob _
          | RefCountDecInt _ | RawFree _ | RawFreeSized _ | MappedFree _ ->
              retain emptyExprAvailability emptyExprAvailability
          | Mov (_, _, Some typ) when not (isCrossBlockCSEType typ) ->
              retain
                (clearScalarHeapLoadAvailability exprMap)
                emptyExprAvailability
          | Phi (_, _, Some typ) when not (isCrossBlockCSEType typ) ->
              retain
                (clearScalarHeapLoadAvailability exprMap)
                emptyExprAvailability
          | Mov _ | Phi _ -> retain exprMap exported
          | FloatSqrt _ | FloatAbs _ | FloatNeg _ | Int64ToFloat _
          | FloatToInt64 _ | FloatToBits _ ->
              retain (clearDirectCallAvailability exprMap) emptyExprAvailability
          | _ ->
              retain
                (clearHeapLoadAndDirectCallAvailability exprMap)
                emptyExprAvailability)
        ([], available, available, false)
        block.instrs
    in
    ({ block with instrs = List.rev instrs }, exported, changed)
  in
  let topology =
    match existingTopology with
    | Some topology -> topology
    | None -> T.buildDominatorTopology cfg
  in
  let children = S.buildDomTree topology.T.immediateDominators in
  let rec optimize available label (blocks, exits, changed) =
    match LabelMap.find_opt label cfg.blocks with
    | None ->
        Crash.crash ("MIR CSE: missing dominator-tree block " ^ labelText label)
    | Some block ->
        let block, available, blockChanged = optimizeBlock available block in
        List.fold_left
          (fun state child -> optimize available child state)
          ( LabelMap.add label block blocks,
            LabelMap.add label available exits,
            changed || blockChanged )
          (Option.value ~default:[] (LabelMap.find_opt label children))
  in
  let reachable =
    optimize emptyExprAvailability cfg.entry
      (LabelMap.empty, LabelMap.empty, false)
  in
  let blocks, exits, changed =
    LabelMap.fold
      (fun label block ((blocks, exits, changed) as state) ->
        if LabelMap.mem label blocks then state
        else
          let block, available, blockChanged =
            optimizeBlock emptyExprAvailability block
          in
          ( LabelMap.add label block blocks,
            LabelMap.add label available exits,
            changed || blockChanged ))
      cfg.blocks reachable
  in
  let optimized, preChanged =
    applyPartialRedundancyElimination exits { cfg with blocks }
  in
  let topology =
    if LabelMap.cardinal optimized.blocks = LabelMap.cardinal blocks then
      topology
    else T.buildDominatorTopology optimized
  in
  (optimized, changed || preChanged, topology)

let applyCSEWithEffectFreeCalls effectFreeFunctions cfg =
  let optimized, changed, _ =
    applyCSEWithEffectFreeCallsAndTopology None effectFreeFunctions cfg
  in
  (optimized, changed)

let applyCSE cfg =
  applyCSEWithEffectFreeCalls SpecializationIdentity.FunctionSet.empty cfg
