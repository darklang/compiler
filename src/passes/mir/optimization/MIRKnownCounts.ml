(* MIRKnownCounts.ml - Interpret physical owners before selecting native RC
   operations. A borrow or copy of a pointer does not create an owner. *)
[@@@warning "-4"]

open MIR
module R = VRegMap
module S = VRegSet
module F = SpecializationIdentity.FunctionSet
module Facts = MIROptimizationFacts
module Memory = MemoryModel
module Offsets = Map.Make (Int)
module Positions = Set.Make (Int)

type storage = Buffer | Fixed of int
type summaries = { readers : F.t; fresh : storage FunctionIdMap.t }

let foldInstructions f initial cfg =
  LabelMap.fold
    (fun _ block acc -> List.fold_left f acc block.instrs)
    cfg.blocks initial

(* A reader may follow arbitrary fields, but cannot publish a pointer, read
   a count through a raw view, or transfer ownership. Check recursive groups
   together, including calls rewritten as loop phis. *)
let reader targets func =
  let safe = function
    | HeapLoad _ | Mov _ | Phi _ | BinOp _ | UnaryOp _ | FloatSqrt _
    | FloatAbs _ | FloatNeg _ | Int64ToFloat _ | FloatToInt64 _ | FloatToBits _
    | RuntimeError _ ->
        true
    | Call (_, id, _, _, _) | TailCall (id, _, _, _) -> F.mem id targets
    | _ -> false
  in
  EscapeAnalysisFacts.isScalarType func.returnType
  && LabelMap.for_all
       (fun _ block -> List.for_all safe block.instrs)
       func.cfg.blocks

let allocation fresh = function
  | HeapAlloc (reg, Memory.Counted (bytes, 1)) -> Some (reg, Fixed bytes)
  | StringConcat (reg, _, _, _) -> Some (reg, Buffer)
  | Call (reg, id, _, _, _) ->
      Option.map
        (fun storage -> (reg, storage))
        (FunctionIdMap.tryFind id fresh)
  | _ -> None

(* Return a fresh root only if all exits agree and the only other uses are
   payload initialization and reads. Child storage may still be shared. *)
let freshResult fresh func =
  let inspect (roots, exposed) instr =
    let roots =
      match allocation fresh instr with
      | Some (reg, storage) -> R.add reg storage roots
      | None -> roots
    in
    let exposed =
      match instr with
      | HeapStore (_, _, Register reg, _) -> S.add reg exposed
      | HeapStore _ | HeapLoad _ -> exposed
      | _ -> Facts.foldInstrUses (fun set reg -> S.add reg set) exposed instr
    in
    (roots, exposed)
  in
  let roots, exposed = foldInstructions inspect (R.empty, S.empty) func.cfg in
  let exits =
    LabelMap.fold
      (fun _ block exits ->
        match block.terminator with
        | Ret (Register reg) when not (S.mem reg exposed) ->
            R.find_opt reg roots :: exits
        | Ret _ -> None :: exits
        | _ -> exits)
      func.cfg.blocks []
  in
  match exits with
  | Some storage :: rest when List.for_all (( = ) (Some storage)) rest ->
      Some storage
  | _ -> None

let readers components =
  let group known functions =
    let targets =
      List.fold_left (fun ids func -> F.add func.id ids) known functions
    in
    if List.for_all (reader targets) functions then targets else known
  in
  let readers =
    List.fold_left
      (fun known component ->
        List.fold_left group known component.CallGraphSchedule.sccs)
      F.empty components
  in
  { readers; fresh = FunctionIdMap.empty }

(* A private graph is closed under stores. A pointer used outside the graph
   requires its ordinary layout, as do the children its destroyer will read. *)
let privateCandidates readers cfg =
  let collect roots = function
    | HeapAlloc (reg, Memory.Counted (bytes, 1))
      when bytes >= 8 && bytes <= 8192 && bytes mod 8 = 0 ->
        S.add reg roots
    | _ -> roots
  in
  let roots = foldInstructions collect S.empty cfg in
  if S.is_empty roots then roots
  else
    let reject set reg = S.remove reg set in
    let inspect (roots, children) = function
      | HeapStore (parent, _, Register child, _) when S.mem child roots ->
          let prior = Option.value ~default:[] (R.find_opt parent children) in
          (roots, R.add parent (child :: prior) children)
      | HeapStore _ | HeapLoad _
      | RefCountInc (_, _, GenericHeap, _)
      | RefCountDec (_, _, GenericHeap, _) ->
          (roots, children)
      | Call (_, target, _, _, _) when F.mem target readers -> (roots, children)
      | instr -> (Facts.foldInstrUses reject roots instr, children)
    in
    let candidates, children =
      LabelMap.fold
        (fun _ block state ->
          let roots, children = List.fold_left inspect state block.instrs in
          (Facts.foldTerminatorUses reject roots block.terminator, children))
        cfg.blocks (roots, R.empty)
    in
    let rec exclude candidates = function
      | [] -> candidates
      | parent :: rest ->
          let children =
            Option.value ~default:[] (R.find_opt parent children)
          in
          let candidates, rest =
            List.fold_left
              (fun ((remaining, pending) as state) child ->
                if S.mem child remaining then
                  (S.remove child remaining, child :: pending)
                else state)
              (candidates, rest) children
          in
          exclude candidates rest
    in
    let outside =
      R.fold
        (fun id _ work -> if S.mem id candidates then work else id :: work)
        children []
    in
    exclude candidates outside

type field = Private of vReg | Stored of operand
type blockState = { bytes : int; owners : int; fields : field Offsets.t }

(* A private parent can still own ordinary, externally shared buffers. Use
   the original SSA value at the same destruction point. The normal buffer
   operations preserve literal sentinels and tagged immediate integers. *)
let releaseBuffer value plan (live, emitted) =
  let release instr = Ok (live, instr :: emitted) in
  match (plan, value) with
  | Memory.DynamicBufferRelease Memory.DynamicStringBuffer, StringSymbol _ ->
      Ok (live, emitted)
  | Memory.DynamicBufferRelease Memory.DynamicStringBuffer, Register _ ->
      release (RefCountDecString value)
  | Memory.DynamicBufferRelease Memory.DynamicBlobBuffer, Register _ ->
      release (RefCountDecBlob value)
  | Memory.DynamicBufferRelease Memory.DynamicIntBuffer, Register _ ->
      release (RefCountDecInt value)
  | _ -> Error ()

(* Execute each physical edge, including repeated fields. No dynamic drop is
   suppressed unless the complete release plan matches known private storage. *)
let rec drop reg plan (live, emitted) =
  match (R.find_opt reg live, plan) with
  | ( Some root,
      Memory.RootRelease
        (bytes, Memory.GenericHeap, Memory.FixedBlockPayloadRelease (_, fields))
    )
    when root.bytes = bytes ->
      if root.owners > 1 then
        Ok (R.add reg { root with owners = root.owners - 1 } live, emitted)
      else
        let rec release remaining state = function
          | [] ->
              (* The plan omits scalar fields, but must consume every private
                 edge exactly once, including duplicate child pointers. *)
              if
                Offsets.exists
                  (fun _ -> function Private _ -> true | Stored _ -> false)
                  remaining
              then Error ()
              else Ok state
          | Memory.FieldRelease (offset, plan) :: rest ->
              let result =
                match Offsets.find_opt offset remaining with
                | Some (Private child) -> drop child plan state
                | Some (Stored value) -> releaseBuffer value plan state
                | None -> Error ()
              in
              Result.bind result (fun next ->
                  release (Offsets.remove offset remaining) next rest)
        in
        let state = release root.fields (R.remove reg live, emitted) fields in
        Result.map
          (fun (live, emitted) ->
            ( live,
              RecycleFixedBlock
                (reg, Memory.allocationClass (Memory.Uncounted bytes))
              :: emitted ))
          state
  | _ -> Error ()

(* Each retain adds one guaranteed owner even for a borrowed buffer whose
   initial count is unknown. A matching release cannot be final if every
   intervening release was also matched. Treat possible observers as barriers
   for ALL registers since two different arguments may alias. Leave unmatched
   operations in place, including the last release of a fresh buffer. *)
let cancelBufferPairs readers privateRoot instrs =
  let rec scan pending removed index = function
    | [] -> removed
    | instr :: rest -> (
        let next pending = scan pending removed (index + 1) rest in
        let retain reg kind =
          let earlier = Option.value ~default:[] (R.find_opt reg pending) in
          next (R.add reg ((kind, index) :: earlier) pending)
        in
        let release reg kind =
          match R.find_opt reg pending with
          | Some ((stored, first) :: earlier) when stored = kind ->
              let removed = Positions.add index (Positions.add first removed) in
              scan (R.add reg earlier pending) removed (index + 1) rest
          | _ -> next R.empty
        in
        match instr with
        | RefCountIncString (Register reg) ->
            retain reg Memory.DynamicStringBuffer
        | RefCountDecString (Register reg) ->
            release reg Memory.DynamicStringBuffer
        | RefCountIncBlob (Register reg) -> retain reg Memory.DynamicBlobBuffer
        | RefCountDecBlob (Register reg) -> release reg Memory.DynamicBlobBuffer
        | RefCountIncInt (Register reg) -> retain reg Memory.DynamicIntBuffer
        | RefCountDecInt (Register reg) -> release reg Memory.DynamicIntBuffer
        | HeapStore (parent, _, _, _) when privateRoot parent -> next pending
        | Call (_, id, _, _, _) when F.mem id readers -> next pending
        | Mov _ | BinOp _ | UnaryOp _ | HeapLoad _ | HeapAlloc _
        | RecycleFixedBlock _ | RawAlloc _ | RawFree _ ->
            next pending
        | _ -> next R.empty)
  in
  let removed = scan R.empty Positions.empty 0 instrs in
  if Positions.is_empty removed then instrs
  else List.filteri (fun i _ -> not (Positions.mem i removed)) instrs

let privateGraph readers cfg =
  let candidates = privateCandidates readers cfg in
  let privateRoot reg = S.mem reg candidates in
  let step (live, emitted) instr =
    let keep live = Ok (live, instr :: emitted) in
    match instr with
    | HeapAlloc (reg, Memory.Counted (bytes, 1)) when privateRoot reg ->
        if R.mem reg live then Error ()
        else
          let root = { bytes; owners = 1; fields = Offsets.empty } in
          Ok
            ( R.add reg root live,
              HeapAlloc (reg, Memory.Uncounted bytes) :: emitted )
    | RefCountInc (reg, size, GenericHeap, _) when privateRoot reg -> (
        match R.find_opt reg live with
        | Some root when size = root.bytes ->
            Ok (R.add reg { root with owners = root.owners + 1 } live, emitted)
        | _ -> Error ())
    | HeapLoad (_, parent, offset, _) when privateRoot parent -> (
        (* A projection of another private allocation would introduce a new
           alias. Only allow reads that cannot expose one. *)
        match
          Option.bind (R.find_opt parent live) (fun root ->
              Offsets.find_opt offset root.fields)
        with
        | Some (Stored _) -> keep live
        | Some (Private _) | None -> Error ())
    | HeapStore (parent, offset, src, _) when privateRoot parent -> (
        match R.find_opt parent live with
        | Some root
          when offset >= 0
               && offset mod 8 = 0
               && offset < root.bytes
               && not (Offsets.mem offset root.fields) -> (
            let store field =
              let fields = Offsets.add offset field root.fields in
              keep (R.add parent { root with fields } live)
            in
            match src with
            | Register child when privateRoot child ->
                if R.mem child live then store (Private child) else Error ()
            | _ -> store (Stored src))
        | _ -> Error ())
    | RefCountDec (reg, _, GenericHeap, metadata) when privateRoot reg -> (
        match Option.bind metadata (fun m -> m.Memory.releasePlan) with
        | Some plan -> drop reg plan (live, emitted)
        | None -> Error ())
    | _ -> keep live
  in
  let equal a b =
    a.bytes = b.bytes && a.owners = b.owners
    && Offsets.equal ( = ) a.fields b.fields
  in
  (* Identical incoming counts and edges form a loop invariant. A disagreement
     invalidates the entire layout decision, including earlier predecessors. *)
  let rec walk visited blocks = function
    | [] ->
        if LabelMap.cardinal blocks = LabelMap.cardinal cfg.blocks then
          { cfg with blocks }
        else cfg
    | (label, live) :: rest -> (
        match LabelMap.find_opt label visited with
        | Some prior ->
            if R.equal equal prior live then walk visited blocks rest else cfg
        | None -> (
            let block =
              match LabelMap.find_opt label cfg.blocks with
              | Some block -> block
              | None -> Crash.crash "Missing MIR ownership successor"
            in
            let result =
              List.fold_left
                (fun state instr -> Result.bind state (fun s -> step s instr))
                (Ok (live, []))
                block.instrs
            in
            match result with
            | Error () -> cfg
            | Ok (after, reversed) ->
                let successors = MIRGraphAnalysis.getSuccessors block in
                if successors = [] && not (R.is_empty after) then cfg
                else
                  let pending =
                    List.fold_left
                      (fun work next -> (next, after) :: work)
                      rest successors
                  in
                  let instrs =
                    cancelBufferPairs readers privateRoot (List.rev reversed)
                  in
                  walk
                    (LabelMap.add label live visited)
                    (LabelMap.add label { block with instrs } blocks)
                    pending))
  in
  if S.is_empty candidates then cfg
  else walk LabelMap.empty LabelMap.empty [ (cfg.entry, R.empty) ]

(* Outside closed graphs we can still postpone updates until the first
   publication. The runtime count agrees with the abstract count at every
   block boundary. Unrelated calls cannot name an unpublished allocation. *)
type count = Exact of int | AtLeast of int

let minimum = function Exact n | AtLeast n -> n

let adjust change = function
  | Exact n -> Exact (n + change)
  | AtLeast n -> AtLeast (n + change)

type known = { storage : storage; count : count; written : int }

type emission = {
  reversed : instr list;
  initialCounts : int R.t;
  local : S.t;
  next : int Lazy.t;
}

let emit instr output = { output with reversed = instr :: output.reversed }
let offset = function Buffer -> 0 | Fixed bytes -> bytes

(* Local fixed allocations have a patchable initial count. For buffers and
   roots from another block, materialize the net change with a single store. *)
let publish reg root output =
  let delta = minimum root.count - root.written in
  if delta = 0 then output
  else
    match root.count with
    | Exact n when S.mem reg output.local && n <= 65535 ->
        { output with initialCounts = R.add reg n output.initialCounts }
    | Exact n ->
        emit
          (HeapStore
             (reg, offset root.storage, Int64Const (Int64.of_int n), None))
          output
    | AtLeast _ ->
        (* Different predecessors supplied different counts. The lower bound
       proves no decrement can destroy the root, but only the delta is known. *)
        let id = Lazy.force output.next in
        let before = VReg id and after = VReg (id + 1) in
        let off = offset root.storage in
        { output with next = Lazy.from_val (id + 2) }
        |> emit (HeapLoad (before, reg, off, None))
        |> emit
             (BinOp
                ( after,
                  Add,
                  Register before,
                  Int64Const (Int64.of_int delta),
                  AST.TInt64 ))
        |> emit (HeapStore (reg, off, Register after, None))

let finish output =
  let initialize = function
    | HeapAlloc (reg, Memory.Counted (size, 1)) as original -> (
        match R.find_opt reg output.initialCounts with
        | Some n -> HeapAlloc (reg, Memory.Counted (size, n))
        | None -> original)
    | instr -> instr
  in
  if R.is_empty output.initialCounts then List.rev output.reversed
  else List.rev_map initialize output.reversed

let trivialDrop = function
  | RefCountDec
      ( reg,
        size,
        GenericHeap,
        Some
          {
            Memory.releasePlan =
              Some
                (Memory.RootRelease
                   ( bytes,
                     Memory.GenericHeap,
                     Memory.FixedBlockPayloadRelease (_, []) ));
            _;
          } )
    when size = bytes ->
      Some reg
  | _ -> None

let adjustment = function
  | RefCountInc (reg, size, GenericHeap, _) -> Some (reg, Fixed size, 1)
  | RefCountDec (reg, size, GenericHeap, _) -> Some (reg, Fixed size, -1)
  | RefCountIncString (Register reg) -> Some (reg, Buffer, 1)
  | RefCountDecString (Register reg) -> Some (reg, Buffer, -1)
  | _ -> None

let defer summaries cfg =
  let tracked =
    foldInstructions
      (fun regs instr ->
        match adjustment instr with
        | Some (reg, _, 1) -> S.add reg regs
        | _ ->
            Option.fold ~none:regs
              ~some:(fun reg -> S.add reg regs)
              (trivialDrop instr))
      S.empty cfg
  in
  if S.is_empty tracked then cfg
  else
    let expose ((known, emitted) as state) reg =
      match R.find_opt reg known with
      | None -> state
      | Some root -> (R.remove reg known, publish reg root emitted)
    in
    let ordinary state instr =
      let known, emitted =
        match instr with
        | TailCall _ | IndirectTailCall _ | ClosureTailCall _ | RuntimeError _
        | RuntimeErrorString _ ->
            let roots, output = state in
            (R.empty, R.fold publish roots output)
        | HeapStore (_, _, Register child, _) -> expose state child
        | HeapStore _ | HeapLoad _ -> state
        | Call (_, id, _, _, _) when F.mem id summaries.readers -> state
        | _ -> Facts.foldInstrUses expose state instr
      in
      let known =
        match allocation summaries.fresh instr with
        | Some (reg, storage) when S.mem reg tracked && offset storage <= 8192
          ->
            R.add reg { storage; count = Exact 1; written = 1 } known
        | _ -> known
      in
      let output =
        match instr with
        | HeapAlloc (reg, Memory.Counted (_, 1)) when R.mem reg known ->
            { emitted with local = S.add reg emitted.local }
        | _ -> emitted
      in
      (known, emit instr output)
    in
    let step ((known, emitted) as state) instr =
      match adjustment instr with
      | Some (reg, storage, change) -> (
          match R.find_opt reg known with
          | Some root
            when root.storage = storage && minimum root.count + change > 0 ->
              ( R.add reg { root with count = adjust change root.count } known,
                emitted )
          | Some { storage = Fixed size; count = Exact 1; _ }
            when storage = Fixed size && change = -1
                 && trivialDrop instr = Some reg ->
              (R.remove reg known, emit (RecycleFixedBlock (reg, size)) emitted)
          | _ -> ordinary state instr)
      | None -> ordinary state instr
    in
    let run next entry block =
      let output =
        { reversed = []; initialCounts = R.empty; local = S.empty; next }
      in
      let known, reversed = List.fold_left step (entry, output) block.instrs in
      let reversed = R.fold publish known reversed in
      let after =
        R.map (fun root -> { root with written = minimum root.count }) known
      in
      (after, finish reversed, reversed.next)
    in
    (* SSA identity and storage must agree. Keep the weakest guaranteed
       owner count at a join and revisit successors whenever it decreases. *)
    let intersect left right =
      R.merge
        (fun _ x y ->
          match (x, y) with
          | Some a, Some b when a = b -> x
          | Some a, Some b when a.storage = b.storage ->
              let bound = min (minimum a.count) (minimum b.count) in
              Some
                { storage = a.storage; count = AtLeast bound; written = bound }
          | _ -> None)
        left right
    in
    let rec visit next entries blocks = function
      | [] -> { cfg with blocks }
      | (label, incoming) :: rest ->
          let previous = LabelMap.find_opt label entries in
          let entry =
            Option.fold ~none:incoming ~some:(intersect incoming) previous
          in
          if Option.fold ~none:false ~some:(R.equal ( = ) entry) previous then
            visit next entries blocks rest
          else
            let block =
              match LabelMap.find_opt label cfg.blocks with
              | Some block -> block
              | None -> Crash.crash "Missing MIR count successor"
            in
            let after, instrs, next = run next entry block in
            let pending =
              List.fold_left
                (fun work next -> (next, after) :: work)
                rest
                (MIRGraphAnalysis.getSuccessors block)
            in
            visit next
              (LabelMap.add label entry entries)
              (LabelMap.add label { block with instrs } blocks)
              pending
    in
    visit
      (lazy (MIRInduction.nextRegisterId cfg))
      LabelMap.empty cfg.blocks
      [ (cfg.entry, R.empty) ]

let optimize summaries func =
  let cfg = privateGraph summaries.readers func.cfg in
  let cfg = defer summaries cfg in
  { func with cfg }

(* Infer fresh results only after constant propagation. A concat whose inputs
   fold to literals may return an immortal symbol instead of a fresh buffer.
   Functions in the same batch call only earlier batches or their SCC peers. *)
let optimizeBatch summaries functions =
  let fresh =
    List.fold_left
      (fun facts func ->
        match func.returnType with
        | AST.TString | AST.TTuple _ | AST.TRecord _ -> (
            match freshResult summaries.fresh func with
            | Some storage -> FunctionIdMap.add func.id storage facts
            | None -> facts)
        | _ -> facts)
      summaries.fresh functions
  in
  (List.map (optimize summaries) functions, { summaries with fresh })
