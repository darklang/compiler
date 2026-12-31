(* MIRLoopInvariantMotion.ml - Build preheaders and hoist proven loop-invariant operations. *)
[@@@warning "-4"]

open MIR
module S = MIRGraphAnalysis
module F = MIROptimizationFacts
module T = MIRLoopTopology

(*
   Scalar results can move across loop iterations without changing ownership.
*)
let isScalarReturnType = MIRUnrolling.isScalarValueType

let isHoistableInstr purity = function
  | BinOp (_, (Div | Mod), _, divisor, typ) when typ <> AST.TFloat64 -> (
      match divisor with Int64Const value -> value <> 0L | _ -> false)
  | BinOp _ | UnaryOp _ | HeapLoad _ | FloatSqrt _ | FloatAbs _ | FloatNeg _
  | Int64ToFloat _ | FloatToInt64 _ | FloatToBits _ ->
      true
  | Call (_, fn, _, _, typ) ->
      isScalarReturnType typ
      && Option.exists
           (fun summary ->
             not
               (summary.F.observableEffects || summary.F.mayTrap
              || summary.F.mayDiverge))
           (FunctionIdMap.tryFind fn purity)
  | _ -> false

let canCacheCall purity fn typ =
  isScalarReturnType typ
  && Option.exists
       (fun summary ->
         (not (summary.F.observableEffects || summary.F.readsMutableState))
         && (summary.F.mayTrap || summary.F.mayDiverge))
       (FunctionIdMap.tryFind fn purity)

let loopPreservesMemory purity cfg blocks =
  let preserves = function
    | Call (_, fn, _, _, _) | TailCall (fn, _, _, _) ->
        Option.exists
          (fun summary -> not summary.F.observableEffects)
          (FunctionIdMap.tryFind fn purity)
    | RuntimeError _ | RuntimeErrorString _ -> true
    | BinOp _ -> true
    | instr -> not (F.hasSideEffects instr)
  in
  LabelSet.for_all
    (fun label ->
      match LabelMap.find_opt label cfg.blocks with
      | Some block -> List.for_all preserves block.instrs
      | None -> Crash.crash "LICM loop contains a missing block")
    blocks

let nextInt value = Int32.to_int (Int32.add (Int32.of_int value) 1l)
let compareLabel (Label a) (Label b) = StringOrder.compare a b

let loopKeepsLengthsInRegisters cfg blocks =
  LabelSet.for_all
    (fun label ->
      match LabelMap.find_opt label cfg.blocks with
      | Some block ->
          List.for_all
            (function
              | RuntimeError _ | RuntimeErrorString _ -> true
              | instr -> not (F.hasSideEffects instr))
            block.instrs
      | None -> Crash.crash "LICM loop contains a missing block")
    blocks

let distinctLabels labels =
  let _, result =
    List.fold_left
      (fun (seen, result) label ->
        if LabelSet.mem label seen then (seen, result)
        else (LabelSet.add label seen, label :: result))
      (LabelSet.empty, []) labels
  in
  List.rev result

let loopDefs (cfg : cfg) blocks =
  LabelSet.fold
    (fun label defs ->
      match LabelMap.find_opt label cfg.blocks with
      | None -> defs
      | Some block ->
          List.fold_left
            (fun defs instr ->
              match F.getInstrDest instr with
              | Some dest -> VRegSet.add dest defs
              | None -> defs)
            defs block.instrs)
    blocks VRegSet.empty

(*
   Create preheaders only for reducible loops whose direct invariant work can use one.
   A header entered from several edges cannot receive LICM output directly: any
   hoisted definition would not dominate all entries.  This normalizes those entry
   edges to one block and preserves SSA by merging each header phi's outside values
   in a new preheader phi.  Existing simple preheaders are deliberately unchanged.
*)
let canonicalizeLoopPreheaders hoistable (topology : T.loopTopology) (cfg : cfg) =
  let fresh (cfg : cfg) (Label header) =
    let rec choose index =
      let suffix =
        if index = 0 then "preheader" else "preheader_" ^ string_of_int index
      in
      let candidate = Label (header ^ "_" ^ suffix) in
      if LabelMap.mem candidate cfg.blocks then choose (nextInt index)
      else candidate
    in
    choose 0
  in
  let rewriteTarget header preheader = function
    | Jump target when target = header -> Jump preheader
    | Branch (condition, yes, no) ->
        Branch
          ( condition,
            (if yes = header then preheader else yes),
            if no = header then preheader else no )
    | term -> term
  in
  let loops = topology.T.loops in
  let ordered =
    LabelMap.bindings loops
    |> List.sort (fun (header, blocks) (header', blocks') ->
        let order =
          Int.compare (LabelSet.cardinal blocks) (LabelSet.cardinal blocks')
        in
        if order = 0 then compareLabel header header' else order)
  in
  let cfg, _, changed =
    List.fold_left
      (fun (cfg, predecessors, changed) (header, blocks) ->
        let outside =
          Option.value ~default:[] (LabelMap.find_opt header predecessors)
          |> List.filter (fun pred -> not (LabelSet.mem pred blocks))
          |> distinctLabels |> List.sort compareLabel
        in
        let simple =
          match outside with
          | [ preheader ] -> (
              match LabelMap.find_opt preheader cfg.blocks with
              | Some block -> block.terminator = Jump header
              | None -> false)
          | _ -> false
        in
        let defs = loopDefs cfg blocks in
        let nested =
          LabelMap.fold
            (fun nestedHeader nestedLoop nested ->
              if nestedHeader <> header && LabelSet.subset nestedLoop blocks
              then LabelSet.union nested nestedLoop
              else nested)
            loops LabelSet.empty
        in
        let hoistable = hoistable (lazy (loopKeepsLengthsInRegisters cfg blocks)) in
        let hasInvariant =
          LabelSet.exists
            (fun label ->
              match LabelMap.find_opt label cfg.blocks with
              | None -> false
              | Some block ->
                  List.exists
                    (fun instr ->
                      match F.getInstrDest instr with
                      | None -> false
                      | Some _ ->
                          hoistable instr
                          && VRegSet.for_all
                               (fun used -> not (VRegSet.mem used defs))
                               (F.getInstrUses instr))
                    block.instrs)
            (LabelSet.diff blocks nested)
        in
        if outside = [] || simple || not hasInvariant then
          (cfg, predecessors, changed)
        else
          match LabelMap.find_opt header cfg.blocks with
          | None -> (cfg, predecessors, changed)
          | Some headerBlock ->
              let preheader = fresh cfg header in
              let prePhis, rewritten, _ =
                List.fold_left
                  (fun (prePhis, rewritten, reg) instr ->
                    match instr with
                    | Phi (dest, sources, typ) -> (
                        let outsideSources =
                          List.filter
                            (fun (_, source) -> List.mem source outside)
                            sources
                        and insideSources =
                          List.filter
                            (fun (_, source) -> not (List.mem source outside))
                            sources
                        in
                        match outsideSources with
                        | [] -> (prePhis, instr :: rewritten, reg)
                        | _ ->
                            let merged = VReg reg in
                            ( Phi (merged, outsideSources, typ) :: prePhis,
                              Phi
                                ( dest,
                                  (Register merged, preheader) :: insideSources,
                                  typ )
                              :: rewritten,
                              nextInt reg ))
                    | _ -> (prePhis, instr :: rewritten, reg))
                  ([], [], MIRInduction.nextRegisterId cfg)
                  headerBlock.instrs
              in
              let preBlock =
                {
                  label = preheader;
                  instrs = List.rev prePhis;
                  terminator = Jump header;
                }
              in
              let blocks =
                LabelMap.mapi
                  (fun label block ->
                    if List.mem label outside then
                      {
                        block with
                        terminator =
                          rewriteTarget header preheader block.terminator;
                      }
                    else if label = header then
                      { block with instrs = List.rev rewritten }
                    else block)
                  cfg.blocks
                |> LabelMap.add preheader preBlock
              in
              let cfg = { cfg with blocks } in
              (cfg, S.buildPredecessors cfg, true))
      (cfg, topology.T.predecessors, false)
      ordered
  in
  (cfg, changed)

let buildCopyMapForLicm (cfg : cfg) =
  let phiDests =
    LabelMap.fold
      (fun _ block dests ->
        List.fold_left
          (fun dests -> function
            | Phi (dest, _, _) -> VRegSet.add dest dests | _ -> dests)
          dests block.instrs)
      cfg.blocks VRegSet.empty
  in
  LabelMap.fold
    (fun _ block copies ->
      List.fold_left
        (fun copies -> function
          | Mov (dest, Register src, _) when dest <> src ->
              if VRegSet.mem dest phiDests || VRegMap.mem dest copies then
                copies
              else VRegMap.add dest src copies
          | _ -> copies)
        copies block.instrs)
    cfg.blocks VRegMap.empty

let resolveCopyForLicm copies operand =
  let rec resolve seen operand =
    match operand with
    | Register reg when not (VRegSet.mem reg seen) -> (
        match VRegMap.find_opt reg copies with
        | Some src -> resolve (VRegSet.add reg seen) (Register src)
        | None -> operand)
    | _ -> operand
  in
  resolve VRegSet.empty operand

let resolveInvariantOperand invariants operand =
  let rec resolve seen operand =
    match operand with
    | Register reg when not (VRegSet.mem reg seen) -> (
        match VRegMap.find_opt reg invariants with
        | Some source -> resolve (VRegSet.add reg seen) source
        | None -> operand)
    | _ -> operand
  in
  resolve VRegSet.empty operand

let findInvariantPhis cfg blocks defs resolveOp =
  let rec find current =
    let next =
      LabelSet.fold
        (fun label current ->
          match LabelMap.find_opt label cfg.blocks with
          | None -> current
          | Some block ->
              List.fold_left
                (fun current instr ->
                  match instr with
                  | Phi (dest, sources, _) -> (
                      let sources =
                        List.map
                          (fun (op, label) ->
                            ( resolveInvariantOperand current (resolveOp op),
                              label ))
                          sources
                      in
                      let outside =
                        List.filter
                          (fun (_, label) -> not (LabelSet.mem label blocks))
                          sources
                      and inside =
                        List.filter
                          (fun (_, label) -> LabelSet.mem label blocks)
                          sources
                      in
                      match outside with
                      | [] -> current
                      | (operand, _) :: rest ->
                          if List.for_all (fun (op, _) -> op = operand) rest
                          then
                            let invariant =
                              match operand with
                              | Register reg ->
                                  (not (VRegSet.mem reg defs))
                                  || VRegMap.mem reg current
                              | _ -> true
                            in
                            let insideOk =
                              List.for_all
                                (fun (op, _) ->
                                  match op with
                                  | Register reg when reg = dest -> true
                                  | _ -> op = operand)
                                inside
                            in
                            if invariant && insideOk then
                              VRegMap.add dest operand current
                            else current
                          else current)
                  | _ -> current)
                current block.instrs)
        blocks current
    in
    if VRegMap.equal ( = ) next current then current else find next
  in
  find VRegMap.empty

(*
   Apply loop-invariant code motion for loops with a simple preheader.
   Discovery can find a consumer in an earlier block on a later
   pass. Schedule the collected instructions by dependency before
   moving them together into the preheader.
*)
let hoistSpeculatableInstructions purity (topology : T.loopTopology) (cfg : cfg)
    =
  let lengthPointers =
    lazy
      (let buffers =
         LabelMap.fold
           (fun _ block pointers ->
             List.fold_left
               (fun pointers -> function
                 | StringToRawPtr (dest, _) | BlobToRawPtr (dest, _) ->
                     VRegSet.add dest pointers
                 | _ -> pointers)
               pointers block.instrs)
           cfg.blocks VRegSet.empty
       in
       LabelMap.fold
         (fun _ block pointers ->
           List.fold_left
             (fun pointers -> function
               | RawGet (_, Register ptr, Int64Const 8L, Some AST.TInt64)
                 when VRegSet.mem ptr buffers -> VRegSet.add ptr pointers
               | _ -> pointers)
             pointers block.instrs)
         cfg.blocks VRegSet.empty)
  in
  let hoistable keepLengths = function
    | RawGet (_, Register ptr, Int64Const 8L, Some AST.TInt64)
    | StringToRawPtr (ptr, _) | BlobToRawPtr (ptr, _) ->
        (* The header of a live String or Bytes value is always readable,
           including for an empty buffer. Its extent never changes. *)
        (* Longer live ranges across calls and ownership effects can spill.
           Leave these cheap reloads in loops with such clobbers. *)
        VRegSet.mem ptr (Lazy.force lengthPointers) && Lazy.force keepLengths
    | instruction -> isHoistableInstr purity instruction
  in
  let cfg, canonicalized = canonicalizeLoopPreheaders hoistable topology cfg in
  let topology =
    if canonicalized then
      match T.tryBuildLoopTopology cfg with
      | Some updated -> updated
      | None ->
          Crash.crash
            "LICM preheader canonicalization removed every reachable loop"
    else topology
  in
  let dominators = (T.buildDominatorTopology cfg).T.immediateDominators in
  let fixedLayout =
    LabelMap.fold
      (fun _ block regs ->
        List.fold_left
          (fun regs instr ->
            match instr with
            | Phi (dest, _, Some (AST.TTuple _ | AST.TRecord _))
            | Mov (dest, _, Some (AST.TTuple _ | AST.TRecord _))
            | HeapLoad (dest, _, _, Some (AST.TTuple _ | AST.TRecord _)) ->
                VRegSet.add dest regs
            | _ -> regs)
          regs block.instrs)
      cfg.blocks VRegSet.empty
  in
  let optimized, changed =
    LabelMap.fold
      (fun header blocks (cfg, changed) ->
        let copies = buildCopyMapForLicm cfg in
        (* A load behind a branch moves out only from a tuple or record: a
           sum payload or a list node may only be readable once that branch
           has checked its tag. *)
        let exiting =
          LabelSet.filter
            (fun label ->
              match LabelMap.find_opt label cfg.blocks with
              | Some block ->
                  List.exists
                    (fun successor -> not (LabelSet.mem successor blocks))
                    (T.getSuccessors block)
              | None -> false)
            blocks
        in
        let runsEveryIteration label =
          LabelSet.for_all
            (fun exit -> T.dominates cfg.entry dominators label exit)
            exiting
        in
        let outside =
          Option.value ~default:[]
            (LabelMap.find_opt header topology.T.predecessors)
          |> List.filter (fun pred -> not (LabelSet.mem pred blocks))
        in
        let preheader =
          match outside with
          | [ label ] -> (
              match LabelMap.find_opt label cfg.blocks with
              | Some block when block.terminator = Jump header -> Some label
              | _ -> None)
          | _ -> None
        in
        match preheader with
        | None -> (cfg, changed)
        | Some preheader ->
            let defs = loopDefs cfg blocks in
            let order =
              header
              :: (LabelSet.elements (LabelSet.remove header blocks)
                 |> List.sort compareLabel)
            in
            let resolveOp = resolveCopyForLicm copies in
            let invariantPhis = findInvariantPhis cfg blocks defs resolveOp in
            let invariantRegs =
              VRegSet.of_list (List.map fst (VRegMap.bindings invariantPhis))
            in
            let rewrite instr =
              let sub = resolveInvariantOperand invariantPhis in
              match instr with
              | BinOp (dest, op, a, b, typ) ->
                  BinOp (dest, op, sub a, sub b, typ)
              | UnaryOp (dest, op, src) -> UnaryOp (dest, op, sub src)
              | Call (dest, fn, args, types, typ) ->
                  Call (dest, fn, List.map sub args, types, typ)
              | HeapLoad (dest, addr, offset, typ) -> (
                  match sub (Register addr) with
                  | Register addr -> HeapLoad (dest, addr, offset, typ)
                  | _ ->
                      Crash.crash
                        "LICM: HeapLoad address should remain a register")
              | RawGet (dest, ptr, offset, typ) -> RawGet (dest, sub ptr, sub offset, typ)
              | StringToRawPtr (dest, source) -> StringToRawPtr (dest, sub source)
              | BlobToRawPtr (dest, source) -> BlobToRawPtr (dest, sub source)
              | FloatSqrt (dest, src) -> FloatSqrt (dest, sub src)
              | FloatAbs (dest, src) -> FloatAbs (dest, sub src)
              | FloatNeg (dest, src) -> FloatNeg (dest, sub src)
              | Int64ToFloat (dest, src) -> Int64ToFloat (dest, sub src)
              | FloatToInt64 (dest, src) -> FloatToInt64 (dest, sub src)
              | FloatToBits (dest, src) -> FloatToBits (dest, sub src)
              | _ -> instr
            in
            let stableMemory = lazy (loopPreservesMemory purity cfg blocks) in
            let hoistable = hoistable (lazy (loopKeepsLengthsInRegisters cfg blocks)) in
            let rec findHoistable invariants hoists =
              let invariants, hoists, changed =
                List.fold_left
                  (fun (invariants, hoists, changed) label ->
                    match LabelMap.find_opt label cfg.blocks with
                    | None -> (invariants, hoists, changed)
                    | Some block ->
                        let found, invariants, blockChanged =
                          List.fold_left
                            (fun (found, invariants, changed) instr ->
                              match F.getInstrDest instr with
                              | None -> (found, invariants, changed)
                              | Some dest ->
                                  let usesInvariant =
                                    VRegSet.for_all
                                      (fun reg ->
                                        (not (VRegSet.mem reg defs))
                                        || VRegSet.mem reg invariants)
                                      (F.getInstrUses instr)
                                  in
                                  if VRegSet.mem dest invariants then
                                    (found, invariants, changed)
                                  else if
                                    hoistable instr
                                    && usesInvariant
                                    &&
                                    match instr with
                                    | Call (_, fn, _, _, _) ->
                                        Option.exists
                                          (fun summary ->
                                            (not summary.F.readsMutableState)
                                            || Lazy.force stableMemory)
                                          (FunctionIdMap.tryFind fn purity)
                                    | HeapLoad (_, addr, _, _) ->
                                        runsEveryIteration label
                                        || VRegSet.mem addr fixedLayout
                                    | _ -> true
                                  then
                                    ( found @ [ instr ],
                                      VRegSet.add dest invariants,
                                      true )
                                  else (found, invariants, changed))
                            ([], invariants, false) block.instrs
                        in
                        let hoists =
                          if found = [] then hoists
                          else
                            LabelMap.add label
                              (Option.value ~default:[]
                                 (LabelMap.find_opt label hoists)
                              @ found)
                              hoists
                        in
                        (invariants, hoists, changed || blockChanged))
                  (invariants, hoists, false)
                  order
              in
              if changed then findHoistable invariants hoists
              else (invariants, hoists)
            in
            let _, hoists = findHoistable invariantRegs LabelMap.empty in
            if LabelMap.is_empty hoists then (cfg, changed)
            else
              let rec orderHoists ordered pending =
                match pending with
                | [] -> List.rev ordered
                | _ -> (
                    let dests =
                      VRegSet.of_list (List.filter_map F.getInstrDest pending)
                    in
                    let selected =
                      List.mapi (fun index instr -> (index, instr)) pending
                      |> List.find_opt (fun (_, instr) ->
                          VRegSet.is_empty
                            (VRegSet.inter (F.getInstrUses instr) dests))
                    in
                    match selected with
                    | None ->
                        Crash.crash
                          "LICM found a cycle among hoisted instructions"
                    | Some (index, instr) ->
                        let remaining =
                          List.mapi (fun i instr -> (i, instr)) pending
                          |> List.filter_map (fun (i, instr) ->
                              if i = index then None else Some instr)
                        in
                        orderHoists (instr :: ordered) remaining)
              in
              let hoisted =
                List.concat_map
                  (fun label ->
                    Option.value ~default:[] (LabelMap.find_opt label hoists))
                  order
                |> orderHoists [] |> List.map rewrite
              in
              let blocks' =
                LabelMap.mapi
                  (fun label block ->
                    if label = preheader then
                      { block with instrs = block.instrs @ hoisted }
                    else if LabelSet.mem label blocks then
                      let dests =
                        Option.value ~default:[]
                          (LabelMap.find_opt label hoists)
                        |> List.filter_map F.getInstrDest
                        |> VRegSet.of_list
                      in
                      {
                        block with
                        instrs =
                          List.filter
                            (fun instr ->
                              match F.getInstrDest instr with
                              | Some dest -> not (VRegSet.mem dest dests)
                              | None -> true)
                            block.instrs;
                      }
                    else block)
                  cfg.blocks
              in
              ({ cfg with blocks = blocks' }, true))
      topology.T.loops (cfg, canonicalized)
  in
  (optimized, changed, topology)

let replaceBackedge cfg header latch =
  let instrs =
    List.map
      (function
        | Phi (reg, sources, typ) ->
            Phi
              ( reg,
                List.filter (fun (_, pred) -> pred <> latch.label) sources,
                typ )
        | instr -> instr)
      header.instrs
  in
  let blocks =
    cfg.blocks
    |> LabelMap.add header.label { header with instrs }
    |> LabelMap.add latch.label latch
  in
  { cfg with blocks }

(* After the first successful comparison, adding one reaches a signed upper
   bound without overflow. A lower-bound guard remains true as the index rises. *)
let tryReturnCountingBound (topology : T.loopTopology) cfg =
  let copies = lazy (resolveCopyForLicm (buildCopyMapForLicm cfg)) in
  let find header blocks =
    match LabelSet.elements (LabelSet.remove header blocks) with
    | [ latch ] -> (
        match
          ( LabelMap.find_opt header cfg.blocks,
            LabelMap.find_opt latch cfg.blocks )
        with
        | Some head, Some body -> (
            match (head.terminator, body.terminator) with
            | Branch (Register condition, enter, exit), Jump back
              when enter = latch && back = header && header <> cfg.entry
                   && Option.exists
                        (fun preds -> List.length preds = 2)
                        (LabelMap.find_opt header topology.T.predecessors) -> (
                match LabelMap.find_opt exit cfg.blocks with
                | Some { instrs = []; terminator = Ret (Register counter); _ }
                  ->
                    let boundComparison = function
                      | BinOp (test, Lt, Register index, bound, AST.TInt64)
                        when index = counter ->
                          Some (test, bound)
                      | _ -> None
                    in
                    let copies = Lazy.force copies in
                    let defs = loopDefs cfg blocks in
                    let phis = findInvariantPhis cfg blocks defs copies in
                    let outside operand =
                      match resolveInvariantOperand phis (copies operand) with
                      | Register reg -> not (VRegSet.mem reg defs)
                      | _ -> true
                    in
                    let stringPointers =
                      List.fold_left
                        (fun pointers -> function
                          | StringToRawPtr (dest, value) when outside value ->
                              VRegSet.add dest pointers
                          | _ -> pointers)
                        VRegSet.empty head.instrs
                    in
                    let lengthReads, guard =
                      head.instrs
                      |> List.filter (function
                        | Phi _ | Mov _ -> false
                        | StringToRawPtr (dest, _) ->
                            not (VRegSet.mem dest stringPointers)
                        | _ -> true)
                      |> List.partition (F.isStringLengthRead stringPointers)
                    in
                    let invariant operand =
                      outside operand
                      || List.exists
                           (fun instr ->
                             match (copies operand, F.getInstrDest instr) with
                             | Register reg, Some dest -> reg = dest
                             | _ -> false)
                           lengthReads
                    in
                    let bound =
                      match guard with
                      | [ upper ] ->
                          Option.bind (boundComparison upper)
                            (fun (test, bound) ->
                              if condition = test then Some (bound, [])
                              else None)
                      | [
                       BinOp (lowerTest, Gte, Register index, lower, AST.TInt64);
                       upper;
                       BinOp
                         ( conjunction,
                           And,
                           Register left,
                           Register right,
                           AST.TBool );
                      ]
                        when index = counter && condition = conjunction ->
                          Option.bind (boundComparison upper)
                            (fun (upperTest, bound) ->
                              if
                                (lowerTest = left && upperTest = right)
                                || (lowerTest = right && upperTest = left)
                              then Some (bound, [ lower ])
                              else None)
                      | _ -> None
                    in
                    Option.bind bound (fun (bound, extra) ->
                        let bound = copies bound in
                        let next =
                          List.find_map
                            (function
                              | Phi (reg, sources, Some AST.TInt64)
                                when reg = counter ->
                                  List.find_map
                                    (fun (op, pred) ->
                                      match copies op with
                                      | Register next when pred = latch ->
                                          Some next
                                      | _ -> None)
                                    sources
                              | _ -> None)
                            head.instrs
                        in
                        match next with
                        | Some next when List.for_all invariant (bound :: extra)
                          ->
                            let increments =
                              MIRInduction.isIncrementByOne AST.TInt64 counter
                                next
                            in
                            if
                              List.exists increments body.instrs
                              && List.for_all
                                   (function
                                     | Mov _ -> true | instr -> increments instr)
                                   body.instrs
                            then
                              Some
                                (replaceBackedge cfg head
                                   {
                                     body with
                                     instrs = [];
                                     terminator = Ret bound;
                                   })
                            else None
                        | _ -> None)
                | _ -> None)
            | _ -> None)
        | _ -> Crash.crash "LICM loop contains a missing block")
    | _ -> None
  in
  LabelMap.bindings topology.T.loops
  |> List.find_map (fun (header, blocks) -> find header blocks)

(* A countdown whose only work replaces its result with the same call has
   the same result after the first successful iteration. Keep the entry guard
   and the original call, including any trap or divergence it can produce. *)
let finishInvariantCallLoop cfg header site dest =
  let headerBlock =
    match LabelMap.find_opt header cfg.blocks with
    | Some block -> block
    | None -> Crash.crash "LICM loop header is missing"
  in
  let phis, guard =
    List.partition (function Phi _ -> true | _ -> false) headerBlock.instrs
  in
  let copy = resolveCopyForLicm (buildCopyMapForLicm cfg) in
  let backedge reg =
    List.find_map
      (function
        | Phi (target, sources, _) when target = reg ->
            List.find_map
              (fun (op, pred) ->
                if pred = site.label then Some (copy op) else None)
              sources
        | _ -> None)
      phis
  in
  match (guard, headerBlock.terminator, site.terminator) with
  | ( [ BinOp (condition, Lte, Register count, Int64Const 0L, AST.TInt64) ],
      Branch (Register test, exit, body),
      Jump target )
    when condition = test && target = header && body = site.label -> (
      match LabelMap.find_opt exit cfg.blocks with
      | Some { instrs = []; terminator = Ret (Register acc); _ }
        when backedge acc = Some (Register dest) ->
          let safeBody =
            List.for_all
              (function
                | Mov _ -> true
                | Call (result, _, _, _, _) -> result = dest
                | BinOp (next, Sub, Register current, Int64Const 1L, AST.TInt64)
                  ->
                    current = count && backedge count = Some (Register next)
                | _ -> false)
              site.instrs
          in
          let decrements =
            List.exists
              (function
                | BinOp (next, Sub, Register current, Int64Const 1L, AST.TInt64)
                  ->
                    current = count && backedge count = Some (Register next)
                | _ -> false)
              site.instrs
          in
          if safeBody && decrements then
            Some
              (replaceBackedge cfg headerBlock
                 { site with terminator = Ret (Register dest) })
          else None
      | _ -> None)
  | _ -> None

(* Split the original call site. A previously computed result becomes
   available on a backedge only after the call has returned on that path. *)
let cacheCall cfg header preheader backedges site prefix dest fn args types typ
    suffix =
  let fresh suffix =
    let (Label name) = site.label in
    let rec choose index =
      let label = Label (name ^ suffix ^ string_of_int index) in
      if LabelMap.mem label cfg.blocks then choose (nextInt index) else label
    in
    choose 0
  in
  let compute = fresh "_licm_compute_" in
  let resume = fresh "_licm_resume_" in
  let next = MIRInduction.nextRegisterId cfg in
  let ready = VReg next in
  let cached = VReg (nextInt next) in
  let computed = VReg (nextInt (nextInt next)) in
  let initial =
    match typ with
    | AST.TBool -> BoolConst false
    | AST.TFloat64 -> FloatSymbol 0.
    | _ -> Int64Const 0L
  in
  let successors = T.getSuccessors site in
  let blocks =
    LabelMap.mapi
      (fun label block ->
        let instrs =
          if List.mem label successors then
            List.map
              (function
                | Phi (reg, sources, typ) ->
                    let sources =
                      List.map
                        (fun (op, pred) ->
                          (op, if pred = site.label then resume else pred))
                        sources
                    in
                    Phi (reg, sources, typ)
                | instr -> instr)
              block.instrs
          else block.instrs
        in
        if label = header then
          let alongBackedges initial previous value =
            (initial, preheader)
            :: List.map
                 (fun (pred, computed) ->
                   ( (if computed then value else previous),
                     if pred = site.label then resume else pred ))
                 backedges
          in
          {
            block with
            instrs =
              Phi
                ( ready,
                  alongBackedges (BoolConst false) (Register ready)
                    (BoolConst true),
                  Some AST.TBool )
              :: Phi
                   ( cached,
                     alongBackedges initial (Register cached) (Register dest),
                     Some typ )
              :: instrs;
          }
        else { block with instrs })
      cfg.blocks
    |> LabelMap.add site.label
         {
           site with
           instrs = prefix;
           terminator = Branch (Register ready, resume, compute);
         }
    |> LabelMap.add compute
         {
           label = compute;
           instrs = [ Call (computed, fn, args, types, typ) ];
           terminator = Jump resume;
         }
    |> LabelMap.add resume
         {
           label = resume;
           instrs =
             Phi
               ( dest,
                 [ (Register cached, site.label); (Register computed, compute) ],
                 Some typ )
             :: suffix;
           terminator = site.terminator;
         }
  in
  { cfg with blocks }

let tryCacheInvariantCall purity (topology : T.loopTopology) cfg =
  let dominators = lazy (T.buildDominatorTopology cfg).T.immediateDominators in
  LabelMap.bindings topology.T.loops
  |> List.find_map (fun (header, blocks) ->
      let incoming =
        Option.value ~default:[]
          (LabelMap.find_opt header topology.T.predecessors)
        |> distinctLabels
      in
      match
        List.partition (fun label -> LabelSet.mem label blocks) incoming
      with
      | (_ :: _ as backedges), [ preheader ] ->
          let invariance =
            lazy
              (let defs = loopDefs cfg blocks in
               let resolve = resolveCopyForLicm (buildCopyMapForLicm cfg) in
               let phis = findInvariantPhis cfg blocks defs resolve in
               let substitute operand =
                 resolveInvariantOperand phis (resolve operand)
               in
               (defs, substitute))
          in
          LabelSet.elements (LabelSet.remove header blocks)
          |> List.find_map (fun label ->
              match LabelMap.find_opt label cfg.blocks with
              | None -> Crash.crash "LICM loop contains a missing block"
              | Some site ->
                  let rec find prefix = function
                    | [] -> None
                    | (Call (dest, fn, args, types, typ) as instr) :: suffix
                      when canCacheCall purity fn typ -> (
                        let defs, substitute = Lazy.force invariance in
                        let args = List.map substitute args in
                        let invariant = function
                          | Register reg -> not (VRegSet.mem reg defs)
                          | _ -> true
                        in
                        if not (List.for_all invariant args) then
                          find (instr :: prefix) suffix
                        else
                          let available =
                            List.map
                              (fun pred ->
                                ( pred,
                                  T.dominates cfg.entry (Lazy.force dominators)
                                    label pred ))
                              backedges
                          in
                          if not (List.exists snd available) then
                            find (instr :: prefix) suffix
                          else
                            let finished =
                              if LabelSet.cardinal blocks = 2 then
                                finishInvariantCallLoop cfg header site dest
                              else None
                            in
                            match finished with
                            | Some cfg -> Some cfg
                            | None ->
                                Some
                                  (cacheCall cfg header preheader available site
                                     (List.rev prefix) dest fn args types typ
                                     suffix))
                    | instr :: suffix -> find (instr :: prefix) suffix
                  in
                  find [] site.instrs)
      | _ -> None)

let applyLoopInvariantCodeMotionWithPurity purity topology cfg =
  let cfg, changed, topology =
    hoistSpeculatableInstructions purity topology cfg
  in
  match tryReturnCountingBound topology cfg with
  | Some cfg -> (cfg, true, T.tryBuildLoopTopology cfg)
  | None -> (
      match tryCacheInvariantCall purity topology cfg with
      | None -> (cfg, changed, Some topology)
      | Some cfg -> (cfg, true, T.tryBuildLoopTopology cfg))

let applyLoopInvariantCodeMotion cfg =
  match T.tryBuildLoopTopology cfg with
  | None -> (cfg, false)
  | Some topology ->
      let cfg, changed, _ =
        applyLoopInvariantCodeMotionWithPurity FunctionIdMap.empty topology cfg
      in
      (cfg, changed)
