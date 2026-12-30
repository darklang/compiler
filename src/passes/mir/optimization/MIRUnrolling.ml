(* MIRUnrolling.ml - Unroll bounded counted loops and thread proven scalar backedges. *)
[@@@warning "-4"]

open MIR
module F = MIROptimizationFacts
module S = MIRGraphAnalysis
module T = MIRLoopTopology
module I = MIRInduction

(*
   Scalar values can be duplicated or moved without changing ownership.
*)
let isScalarValueType = function
  | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8 | AST.TUInt16
  | AST.TUInt32 | AST.TUInt64 | AST.TBool | AST.TFloat64 | AST.TUnit ->
      true
  | _ -> false

type countedLoopUnrollCandidate = {
  header : label;
  latch : label;
  exit : label;
  guard : instr;
  guardResult : vReg;
  phiBackedges : operand VRegMap.t;
  latchBlock : basicBlock;
  exitInstrs : instr list;
  exitResult : operand;
}

let maxUnrolledBodyInstructions = 12

let isUnrollableScalarInstr = function
  | Mov (_, _, Some typ) -> isScalarValueType typ
  | BinOp (_, _, _, _, typ) -> isScalarValueType typ
  | UnaryOp _ | FloatSqrt _ | FloatAbs _ | FloatNeg _ | Int64ToFloat _
  | FloatToInt64 _ | FloatToBits _ ->
      true
  | _ -> false

let isScalarExitResult headerPhis exitInstrs = function
  | Int64Const _ | BoolConst _ | FloatSymbol _ -> true
  | Register reg ->
      List.exists
        (fun instr -> F.getInstrDest instr = Some reg)
        (headerPhis @ exitInstrs)
  | _ -> false

let substituteUnrolledOperand substitutions operand =
  match operand with
  | Register reg ->
      Option.value ~default:operand (VRegMap.find_opt reg substitutions)
  | _ -> operand

let cloneScalarInstr substitutions destination instr =
  let sub = substituteUnrolledOperand substitutions in
  match instr with
  | Mov (_, source, typ) -> Some (Mov (destination, sub source, typ))
  | BinOp (_, op, a, b, typ) ->
      Some (BinOp (destination, op, sub a, sub b, typ))
  | UnaryOp (_, op, src) -> Some (UnaryOp (destination, op, sub src))
  | FloatSqrt (_, src) -> Some (FloatSqrt (destination, sub src))
  | FloatAbs (_, src) -> Some (FloatAbs (destination, sub src))
  | FloatNeg (_, src) -> Some (FloatNeg (destination, sub src))
  | Int64ToFloat (_, src) -> Some (Int64ToFloat (destination, sub src))
  | FloatToInt64 (_, src) -> Some (FloatToInt64 (destination, sub src))
  | FloatToBits (_, src) -> Some (FloatToBits (destination, sub src))
  | _ -> None

let nextInt id = Int32.to_int (Int32.add (Int32.of_int id) 1l)

let cloneScalarInstrs first initial instrs =
  let state =
    List.fold_left
      (fun state instr ->
        match (state, F.getInstrDest instr) with
        | Some (cloned, substitutions, next), Some original -> (
            let destination = VReg next in
            match cloneScalarInstr substitutions destination instr with
            | Some instruction ->
                Some
                  ( instruction :: cloned,
                    VRegMap.add original (Register destination) substitutions,
                    nextInt next )
            | None -> None)
        | _ -> None)
      (Some ([], initial, first))
      instrs
  in
  Option.map
    (fun (cloned, substitutions, next) ->
      (List.rev cloned, substitutions, next))
    state

let isInvariantCountedLoopBound preheader latch loopBlocks (cfg : cfg) =
  function
  | Register register -> (
      let definitions =
        LabelSet.elements loopBlocks
        |> List.concat_map (fun label ->
            match LabelMap.find_opt label cfg.blocks with
            | Some block -> block.instrs
            | None -> [])
        |> List.filter (fun instr -> F.getInstrDest instr = Some register)
      in
      match definitions with
      | [] -> true
      | [ Phi (destination, sources, Some AST.TInt64) ]
        when destination = register -> (
          let initial =
            List.filter (fun (_, label) -> label = preheader) sources
          and backedge =
            List.filter (fun (_, label) -> label = latch) sources
          in
          match
            (sources, initial, backedge, LabelMap.find_opt latch cfg.blocks)
          with
          | [ _; _ ], [ _ ], [ (Register backedge, _) ], Some block ->
              I.resolveLatchCopy block.instrs backedge = register
          | _ -> false)
      | _ -> false)
  | Int64Const _ -> true
  | _ -> false

let tryCountedLoopUnrollCandidate (cfg : cfg) header loopBlocks =
  let predecessors = S.buildPredecessors cfg in
  let preds =
    Option.value ~default:[] (LabelMap.find_opt header predecessors)
  in
  let outside =
    List.filter (fun label -> not (LabelSet.mem label loopBlocks)) preds
  and inside = List.filter (fun label -> LabelSet.mem label loopBlocks) preds in
  match (outside, inside, LabelMap.find_opt header cfg.blocks) with
  | [ preheader ], [ latch ], Some headerBlock
    when LabelSet.equal loopBlocks (LabelSet.of_list [ header; latch ]) -> (
      let headerPhis, headerBody =
        List.partition
          (function Phi _ -> true | _ -> false)
          headerBlock.instrs
      in
      match
        ( LabelMap.find_opt preheader cfg.blocks,
          LabelMap.find_opt latch cfg.blocks,
          headerBody,
          headerBlock.terminator )
      with
      | ( Some preheaderBlock,
          Some latchBlock,
          [
            (BinOp (guardResult, Gte, Register induction, bound, AST.TInt64) as
             guard);
          ],
          Branch (Register condition, exitLabel, bodyLabel) )
        when preheaderBlock.terminator = Jump header
             && bodyLabel = latch && condition = guardResult
             && latchBlock.terminator = Jump header
             && List.length latchBlock.instrs <= maxUnrolledBodyInstructions
             && List.for_all isUnrollableScalarInstr latchBlock.instrs
             && headerPhis <> []
             && List.for_all
                  (function
                    | Phi (_, _, Some typ) -> isScalarValueType typ | _ -> false)
                  headerPhis
             && isInvariantCountedLoopBound preheader latch loopBlocks cfg bound
        -> (
          let backedges =
            List.filter_map
              (function
                | Phi (destination, sources, _) -> (
                    let initial =
                      List.filter (fun (_, label) -> label = preheader) sources
                    and backedge =
                      List.filter (fun (_, label) -> label = latch) sources
                    in
                    match (sources, initial, backedge) with
                    | [ _; _ ], [ _ ], [ (value, _) ] ->
                        Some (destination, value)
                    | _ -> None)
                | _ -> None)
              headerPhis
          in
          let advances =
            List.find_map
              (fun (destination, backedge) ->
                if destination <> induction then None
                else
                  Some
                    (match backedge with
                    | Register next ->
                        let resolved =
                          I.resolveLatchCopy latchBlock.instrs next
                        in
                        List.exists
                          (I.isIncrementByOne AST.TInt64 induction resolved)
                          latchBlock.instrs
                    | _ -> false))
              backedges
            |> Option.value ~default:false
          in
          match
            (backedges, advances, LabelMap.find_opt exitLabel cfg.blocks)
          with
          | values, true, Some exitBlock
            when List.length values = List.length headerPhis
                 && LabelMap.find_opt exitLabel predecessors = Some [ header ]
                 && List.length exitBlock.instrs <= maxUnrolledBodyInstructions
                 && List.for_all isUnrollableScalarInstr exitBlock.instrs -> (
              match exitBlock.terminator with
              | Ret result
                when isScalarExitResult headerPhis exitBlock.instrs result ->
                  Some
                    {
                      header;
                      latch;
                      exit = exitLabel;
                      guard;
                      guardResult;
                      phiBackedges = VRegMap.of_list values;
                      latchBlock;
                      exitInstrs = exitBlock.instrs;
                      exitResult = result;
                    }
              | _ -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

let freshUnrollLabel (cfg : cfg) (Label baseName) suffix =
  let rec choose index =
    let numbered =
      if index = 0 then suffix else suffix ^ "_" ^ string_of_int index
    in
    let candidate = Label (baseName ^ "_" ^ numbered) in
    if LabelMap.mem candidate cfg.blocks then choose (nextInt index)
    else candidate
  in
  choose 0

let replaceLatchPhiSource candidate substitutions secondLatch = function
  | Phi (destination, sources, typ) ->
      let sources =
        List.map
          (fun (operand, label) ->
            if label = candidate.latch then
              (substituteUnrolledOperand substitutions operand, secondLatch)
            else (operand, label))
          sources
      in
      Phi (destination, sources, typ)
  | instr -> instr

(*
Only a two-block natural loop with one `i >= limit` guard is eligible. The
limit must be invariant, `i` must advance by exactly one, and both the latch and
scalar return path must fit the strict size cap. Calls, allocation, ownership,
memory access, and other effects are rejected. The first iteration retains its
original instruction order; cloned floating-point operations form the second
iteration in the same order, so evaluation is not reassociated.
*)
let applyCountedLoopUnrollingWithTopology (topology : T.loopTopology)
    (cfg : cfg) =
  let candidate =
    LabelMap.bindings topology.T.loops
    |> List.find_map (fun (header, loopBlocks) ->
        tryCountedLoopUnrollCandidate cfg header loopBlocks)
  in
  match candidate with
  | None -> (cfg, false)
  | Some candidate -> (
      let secondLatch = freshUnrollLabel cfg candidate.latch "unroll_second" in
      let remainderExit =
        freshUnrollLabel cfg candidate.exit "unroll_remainder"
      in
      let initial = candidate.phiBackedges and fresh = I.nextRegisterId cfg in
      match cloneScalarInstrs fresh initial [ candidate.guard ] with
      | None -> (cfg, false)
      | Some (clonedGuard, guardSubstitutions, afterGuard) -> (
          match VRegMap.find_opt candidate.guardResult guardSubstitutions with
          | None -> (cfg, false)
          | Some clonedGuardResult -> (
              match
                cloneScalarInstrs afterGuard initial candidate.latchBlock.instrs
              with
              | None -> (cfg, false)
              | Some (secondInstrs, secondValues, afterSecond) -> (
                  match
                    cloneScalarInstrs afterSecond initial candidate.exitInstrs
                  with
                  | None -> (cfg, false)
                  | Some (remainderInstrs, remainderValues, _) -> (
                      match LabelMap.find_opt candidate.header cfg.blocks with
                      | None -> (cfg, false)
                      | Some headerBlock ->
                          let headerBlock =
                            {
                              headerBlock with
                              instrs =
                                List.map
                                  (replaceLatchPhiSource candidate secondValues
                                     secondLatch)
                                  headerBlock.instrs;
                            }
                          in
                          let firstLatch =
                            {
                              candidate.latchBlock with
                              instrs = candidate.latchBlock.instrs @ clonedGuard;
                              terminator =
                                Branch
                                  (clonedGuardResult, remainderExit, secondLatch);
                            }
                          in
                          let secondBlock =
                            {
                              label = secondLatch;
                              instrs = secondInstrs;
                              terminator = Jump candidate.header;
                            }
                          in
                          let remainderBlock =
                            {
                              label = remainderExit;
                              instrs = remainderInstrs;
                              terminator =
                                Ret
                                  (substituteUnrolledOperand remainderValues
                                     candidate.exitResult);
                            }
                          in
                          let blocks =
                            cfg.blocks
                            |> LabelMap.add candidate.header headerBlock
                            |> LabelMap.add candidate.latch firstLatch
                            |> LabelMap.add secondLatch secondBlock
                            |> LabelMap.add remainderExit remainderBlock
                          in
                          ({ cfg with blocks }, true))))))

let applyCountedLoopUnrolling cfg =
  match T.tryBuildLoopTopology cfg with
  | None -> (cfg, false)
  | Some topology -> applyCountedLoopUnrollingWithTopology topology cfg

(* An incoming low-bit test can make an additional loop iteration unconditional.
   Copy only a short scalar backedge and substitute the incoming phi operands. *)
type integerFact = Exact of int64 | LowBit of bool | Unknown

let bit value = Int64.logand value 1L = 1L

let lowBit = function
  | Exact value -> Some (bit value)
  | LowBit value -> Some value
  | Unknown -> None

let operandFact facts = function
  | Int64Const value -> Exact value
  | BoolConst value -> Exact (if value then 1L else 0L)
  | Register reg -> Option.value ~default:Unknown (VRegMap.find_opt reg facts)
  | _ -> Unknown

let bitInstruction = function
  | Mov (_, _, Some AST.TInt64)
  | BinOp (_, (Add | Sub | Mul | BitAnd | Eq | Neq), _, _, AST.TInt64) ->
      true
  | _ -> false

let evaluateBitInstruction facts = function
  | Mov (dest, operand, Some AST.TInt64) ->
      VRegMap.add dest (operandFact facts operand) facts
  | BinOp (dest, op, left, right, AST.TInt64) ->
      let left = operandFact facts left and right = operandFact facts right in
      let compare equal = Exact (if equal = (op = Eq) then 1L else 0L) in
      let fact =
        match (op, left, right) with
        | Add, Exact a, Exact b -> Exact (Int64.add a b)
        | Sub, Exact a, Exact b -> Exact (Int64.sub a b)
        | Mul, Exact a, Exact b -> Exact (Int64.mul a b)
        | BitAnd, Exact a, Exact b -> Exact (Int64.logand a b)
        | BitAnd, Exact 1L, LowBit b | BitAnd, LowBit b, Exact 1L ->
            Exact (if b then 1L else 0L)
        | (Eq | Neq), Exact a, Exact b -> compare (a = b)
        | _ -> (
            match (op, lowBit left, lowBit right) with
            | (Add | Sub), Some a, Some b -> LowBit (a <> b)
            | (Mul | BitAnd), Some a, Some b -> LowBit (a && b)
            | (Eq | Neq), Some a, Some b when a <> b -> compare false
            | _ -> Unknown)
      in
      VRegMap.add dest fact facts
  | _ -> facts

let incomingBit cfg predecessors label =
  let ( let* ) = Option.bind in
  match LabelMap.find_opt label predecessors with
  | Some [ predecessor ] -> (
      let* block = LabelMap.find_opt predecessor cfg.blocks in
      match block.terminator with
      | Branch (Register condition, yes, no) when yes <> no ->
          let* masked, equality =
            List.find_map
              (function
                | BinOp
                    ( dest,
                      ((Eq | Neq) as op),
                      Register reg,
                      Int64Const 0L,
                      AST.TInt64 )
                | BinOp
                    ( dest,
                      ((Eq | Neq) as op),
                      Int64Const 0L,
                      Register reg,
                      AST.TInt64 )
                  when dest = condition ->
                    Some (reg, op = Eq)
                | _ -> None)
              block.instrs
          in
          List.find_map
            (function
              | BinOp (dest, BitAnd, Register reg, Int64Const 1L, AST.TInt64)
              | BinOp (dest, BitAnd, Int64Const 1L, Register reg, AST.TInt64)
                when dest = masked ->
                  Some (reg, LowBit (yes = label <> equality))
              | _ -> None)
            block.instrs
      | _ -> None)
  | _ -> None

let rec bitGuardTarget cfg loopBlocks remaining facts instructions terminator =
  let ( let* ) = Option.bind in
  match terminator with
  | Jump _ -> None
  | Ret _ -> None
  | Branch (condition, yes, no)
    when remaining > 0 && List.for_all bitInstruction instructions -> (
      let facts = List.fold_left evaluateBitInstruction facts instructions in
      let target =
        match operandFact facts condition with
        | Exact 0L -> Some no
        | Exact _ -> Some yes
        | LowBit _ | Unknown -> None
      in
      let* target = target in
      if not (LabelSet.mem target loopBlocks) then None
      else
        let* block = LabelMap.find_opt target cfg.blocks in
        match block.terminator with
        | Jump _ -> Some block
        | Branch _ | Ret _ ->
            bitGuardTarget cfg loopBlocks (remaining - 1) facts block.instrs
              block.terminator)
  | Branch _ -> None

(* A threaded iteration can increment a loop-carried counter again. Combine
   the wrapping constants across the original and copied scalar blocks. *)
let combineThreadedIncrements original cloned =
  let increment = function
    | BinOp (dest, Add, Register source, Int64Const amount, AST.TInt64)
    | BinOp (dest, Add, Int64Const amount, Register source, AST.TInt64) ->
        Some (dest, source, amount)
    | _ -> None
  in
  let track known instr =
    match increment instr with
    | Some (dest, source, amount) -> VRegMap.add dest (source, amount) known
    | None -> known
  in
  let known = List.fold_left track VRegMap.empty original in
  let _, cloned =
    List.fold_left_map
      (fun known instr ->
        let instr =
          match increment instr with
          | Some (dest, source, amount) -> (
              match VRegMap.find_opt source known with
              | Some (base, prior) ->
                  BinOp
                    ( dest,
                      Add,
                      Register base,
                      Int64Const (Int64.add prior amount),
                      AST.TInt64 )
              | None -> instr)
          | None -> instr
        in
        (track known instr, instr))
      known cloned
  in
  cloned

let knownBitBackedge cfg loopBlocks header phis guard predecessors backedge =
  let ( let* ) = Option.bind in
  let* backedgeBlock = LabelMap.find_opt backedge cfg.blocks in
  if
    backedgeBlock.terminator <> Jump header.label
    || List.length backedgeBlock.instrs > 4
  then None
  else
    let* reg, incoming = incomingBit cfg predecessors backedge in
    let facts =
      List.fold_left evaluateBitInstruction
        (VRegMap.singleton reg incoming)
        backedgeBlock.instrs
    in
    let phiSource label sources =
      List.find_map
        (fun (operand, from) -> if from = label then Some operand else None)
        sources
    in
    let rec readPhis substitutions known = function
      | [] -> Some (substitutions, known)
      | Phi (dest, sources, Some AST.TInt64) :: rest ->
          let* operand = phiSource backedge sources in
          readPhis
            (VRegMap.add dest operand substitutions)
            (VRegMap.add dest (operandFact facts operand) known)
            rest
      | _ -> None
    in
    let* substitutions, known = readPhis VRegMap.empty VRegMap.empty phis in
    let* next = bitGuardTarget cfg loopBlocks 2 known guard header.terminator in
    if
      next.label = backedge
      || next.terminator <> Jump header.label
      || List.length next.instrs > 3
    then None
    else
      let available operands = function
        | Register reg -> VRegSet.mem reg operands
        | Int64Const _ -> true
        | _ -> false
      in
      let rec closedBody operands = function
        | [] -> true
        | BinOp (dest, (Add | Sub | Mul | BitAnd), left, right, AST.TInt64)
          :: rest
          when available operands left && available operands right ->
            closedBody (VRegSet.add dest operands) rest
        | BinOp (dest, Div, left, Int64Const 2L, AST.TInt64) :: rest
          when available operands left ->
            closedBody (VRegSet.add dest operands) rest
        | _ -> false
      in
      let inputs =
        VRegMap.fold
          (fun reg _ inputs -> VRegSet.add reg inputs)
          substitutions VRegSet.empty
      in
      if not (closedBody inputs next.instrs) then None
      else
        let* cloned, substitutions, _ =
          cloneScalarInstrs (I.nextRegisterId cfg) substitutions next.instrs
        in
        let rec rebuildPhis = function
          | [] -> Some []
          | Phi (dest, sources, typ) :: rest ->
              let* source = phiSource next.label sources in
              let* operand =
                match source with
                | Int64Const _ -> Some source
                | Register reg -> VRegMap.find_opt reg substitutions
                | _ -> None
              in
              let* rest = rebuildPhis rest in
              let sources =
                List.map
                  (fun (old, from) ->
                    ((if from = backedge then operand else old), from))
                  sources
              in
              Some (Phi (dest, sources, typ) :: rest)
          | _ -> None
        in
        let* phis = rebuildPhis phis in
        let cloned =
          List.map
            (function
              | BinOp (dest, Div, src, Int64Const 2L, AST.TInt64)
                when lowBit (operandFact facts src) = Some false ->
                  BinOp (dest, Shr, src, Int64Const 1L, AST.TInt64)
              | instr -> instr)
            cloned
          |> combineThreadedIncrements backedgeBlock.instrs
        in
        Some
          {
            cfg with
            blocks =
              cfg.blocks
              |> LabelMap.add backedge
                   { backedgeBlock with instrs = backedgeBlock.instrs @ cloned }
              |> LabelMap.add header.label { header with instrs = phis @ guard };
          }

let applyKnownBitThreading (topology : T.loopTopology) (cfg : cfg) =
  let outcome =
    LabelMap.bindings topology.T.loops
    |> List.find_map (fun (label, loopBlocks) ->
        let ( let* ) = Option.bind in
        let* header = LabelMap.find_opt label cfg.blocks in
        let rec splitPhis phis = function
          | (Phi _ as phi) :: rest -> splitPhis (phi :: phis) rest
          | guard -> (List.rev phis, guard)
        in
        let phis, guard = splitPhis [] header.instrs in
        match header.terminator with
        | Branch _ when phis <> [] && List.length guard <= 3 ->
            let* incoming = LabelMap.find_opt label topology.T.predecessors in
            incoming
            |> List.filter (fun backedge ->
                backedge <> label && LabelSet.mem backedge loopBlocks)
            |> List.find_map
                 (knownBitBackedge cfg loopBlocks header phis guard
                    topology.T.predecessors)
        | _ -> None)
  in
  match outcome with Some threaded -> (threaded, true) | None -> (cfg, false)
