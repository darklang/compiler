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

(* A direct result may transfer fresh storage or just read a scalar field of
   its argument. Only the former creates an owner in the caller. *)
type returnFact = Fresh of storage | Projection of int

type summaries = {
  readers : F.t;
  borrowed : Positions.t FunctionIdMap.t;
  results : returnFact FunctionIdMap.t;
}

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

let returnFact summaries id = FunctionIdMap.tryFind id summaries.results

let freshStorage summaries id =
  match returnFact summaries id with
  | Some (Fresh storage) -> Some storage
  | Some (Projection _) | None -> None

let allocation summaries = function
  | HeapAlloc (reg, Memory.Counted (bytes, 1)) -> Some (reg, Fixed bytes)
  | StringConcat (reg, _, _, _) -> Some (reg, Buffer)
  | Call (reg, id, _, _, _) ->
      Option.map (fun storage -> (reg, storage)) (freshStorage summaries id)
  | _ -> None

(* Return a fresh root only if all exits agree and the only other uses are
   payload initialization and reads. Child storage may still be shared. *)
let freshResult summaries func =
  let inspect (roots, exposed) instr =
    let roots =
      match allocation summaries instr with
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

(* A function can borrow one parameter while retaining another, or allocate
   an unrelated result. Track parameter positions, including repeated arguments
   to the same call. This proof covers the root and all its projections. *)
let foldExposedArguments summaries id args f initial =
  if F.mem id summaries.readers then initial
  else
    let safe =
      Option.value ~default:Positions.empty
        (FunctionIdMap.tryFind id summaries.borrowed)
    in
    let rec visit state index = function
      | [] -> state
      | arg :: rest ->
          let state =
            match arg with
            | Register reg when not (Positions.mem index safe) -> f state reg
            | _ -> state
          in
          visit state (index + 1) rest
    in
    visit initial 0 args

(* Work backwards from uses that could observe a header, publish a pointer
   or change ownership. Following phi inputs also handles loop-carried aliases.
   A scalar load ends a pointer path. Untyped projections must be followed. *)
let exposedValues summaries cfg =
  let add set reg = S.add reg set in
  let inspect (uses, sources) instr =
    match instr with
    | (HeapLoad (_, _, _, Some typ) | BinOp (_, _, _, _, typ))
      when EscapeAnalysisFacts.isScalarType typ ->
        (uses, sources)
    | HeapLoad (dest, _, _, _) | Mov (dest, _, _) | Phi (dest, _, _) ->
        (uses, R.add dest instr sources)
    | Call (_, id, args, _, _) | TailCall (id, args, _, _) ->
        (foldExposedArguments summaries id args add uses, sources)
    | _ -> (Facts.foldInstrUses add uses instr, sources)
  in
  let uses, sources =
    LabelMap.fold
      (fun _ block (uses, sources) ->
        let uses = Facts.foldTerminatorUses add uses block.terminator in
        List.fold_left inspect (uses, sources) block.instrs)
      cfg.blocks (S.empty, R.empty)
  in
  let rec propagate seen = function
    | [] -> seen
    | reg :: rest when S.mem reg seen -> propagate seen rest
    | reg :: rest ->
        let work =
          match R.find_opt reg sources with
          | None -> rest
          | Some instr ->
              Facts.foldInstrUses (fun pending reg -> reg :: pending) rest instr
        in
        propagate (S.add reg seen) work
  in
  propagate S.empty (S.elements uses)

(* Start recursive groups with every record and tuple parameter eligible.
   Removing a position can expose arguments in callers, so repeat to stability. *)
let inferBorrows summaries functions =
  let eligible func =
    let params =
      List.mapi (fun i param -> (i, param)) func.typedParams
      |> List.filter_map (fun (i, (param : typedMIRParam)) ->
          match param.typ with
          | AST.TRecord _ | AST.TTuple _ -> Some (i, param.reg)
          | _ -> None)
    in
    if params = [] then None else Some (func, params)
  in
  let candidates = List.filter_map eligible functions in
  let put map id params =
    FunctionIdMap.add id (Positions.of_list (List.map fst params)) map
  in
  let borrowed =
    List.fold_left
      (fun map (func, params) -> put map func.id params)
      summaries.borrowed candidates
  in
  let rec refine summaries candidates =
    let check (borrowed, remaining, changed) (func, params) =
      let excluded = exposedValues summaries func.cfg in
      let kept =
        List.filter (fun (_, reg) -> not (S.mem reg excluded)) params
      in
      let remaining =
        if kept = [] then remaining else (func, kept) :: remaining
      in
      if List.length kept = List.length params then
        (borrowed, remaining, changed)
      else (put borrowed func.id kept, remaining, true)
    in
    let borrowed, remaining, changed =
      List.fold_left check (summaries.borrowed, [], false) candidates
    in
    if changed then refine { summaries with borrowed } remaining else summaries
  in
  refine { summaries with borrowed } candidates

let initialize results components =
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
  { readers; borrowed = FunctionIdMap.empty; results }

(* A private graph is closed under stores. A pointer used outside the graph
   requires its ordinary layout, as do the children its destroyer will read. *)
let privateCandidates summaries cfg =
  (* A fresh call result already has a count word. Track it in the graph
     only when it is stored as a child. Other results go through defer. *)
  let collect ((local, returned, stored) as state) = function
    | HeapAlloc (reg, Memory.Counted (bytes, 1))
      when bytes >= 8 && bytes <= 8192 && bytes mod 8 = 0 ->
        (S.add reg local, returned, stored)
    | Call (reg, id, _, _, (AST.TRecord _ | AST.TTuple _)) -> (
        match freshStorage summaries id with
        | Some (Fixed bytes) when bytes <= 8192 ->
            (local, S.add reg returned, stored)
        | _ -> state)
    | HeapStore (_, _, Register reg, _) -> (local, returned, S.add reg stored)
    | _ -> state
  in
  let local, returned, stored =
    foldInstructions collect (S.empty, S.empty, S.empty) cfg
  in
  let roots = S.union local (S.inter returned stored) in
  if S.is_empty roots then (roots, S.empty)
  else
    let reject set reg = S.remove reg set in
    (* A reader may borrow a private block, but still needs its address.
       Scalar replacement additionally rules out all such calls, stores
       of the block itself and loads of managed fields. *)
    let inspect (roots, children, scalar) = function
      | HeapStore (parent, _, Register child, _) when S.mem child roots ->
          let prior = Option.value ~default:[] (R.find_opt parent children) in
          (roots, R.add parent (child :: prior) children, scalar)
      | HeapStore (_, _, (Register _ | Int64Const _ | BoolConst _), _)
      | RefCountInc (_, _, GenericHeap, _)
      | RefCountDec (_, _, GenericHeap, _) ->
          (roots, children, scalar)
      | HeapLoad (_, _, _, Some typ) when EscapeAnalysisFacts.isScalarType typ
        ->
          (roots, children, scalar)
      | HeapStore (reg, _, _, _) | HeapLoad (_, reg, _, _) ->
          (roots, children, reject scalar reg)
      | Call (_, target, args, _, _) as instr ->
          ( foldExposedArguments summaries target args reject roots,
            children,
            Facts.foldInstrUses reject scalar instr )
      | instr -> (Facts.foldInstrUses reject roots instr, children, scalar)
    in
    let candidates, children, scalar =
      LabelMap.fold
        (fun _ block state ->
          let roots, children, scalar =
            List.fold_left inspect state block.instrs
          in
          ( Facts.foldTerminatorUses reject roots block.terminator,
            children,
            scalar ))
        cfg.blocks
        (roots, R.empty, S.diff local stored)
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
    (exclude candidates outside, scalar)

type field = Private of vReg | Stored of operand
type payload = Local of field Offsets.t | Returned
type blockState = { bytes : int; owners : int; payload : payload }

(* A private parent can still own ordinary, externally shared buffers. Use
   the original SSA register at the same destruction point. A StringSymbol
   stored directly can materialize a new buffer, so its release must still
   read the field through the ordinary parent release plan. *)
let releaseBuffer value plan (live, emitted) =
  let release instr = Ok (live, instr :: emitted) in
  match (plan, value) with
  | Memory.DynamicBufferRelease Memory.DynamicStringBuffer, Register _ ->
      release (RefCountDecString value)
  | Memory.DynamicBufferRelease Memory.DynamicBlobBuffer, Register _ ->
      release (RefCountDecBlob value)
  | Memory.DynamicBufferRelease Memory.DynamicIntBuffer, Register _ ->
      release (RefCountDecInt value)
  | _ -> Error ()

(* Execute each physical edge, including repeated fields. No dynamic drop is
   suppressed unless the complete release plan matches known private storage. *)
let rec drop scalar reg plan (live, emitted) =
  match (R.find_opt reg live, plan) with
  | ( Some root,
      Memory.RootRelease
        (bytes, Memory.GenericHeap, Memory.FixedBlockPayloadRelease (_, fields))
    )
    when root.bytes = bytes -> (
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
                | Some (Private child) -> drop scalar child plan state
                | Some (Stored value) -> releaseBuffer value plan state
                | None -> Error ()
              in
              Result.bind result (fun next ->
                  release (Offsets.remove offset remaining) next rest)
        in
        let recycle layout (live, emitted) =
          ( live,
            RecycleFixedBlock (reg, Memory.allocationClass layout) :: emitted )
        in
        let state = (R.remove reg live, emitted) in
        match root.payload with
        | Local stored when S.mem reg scalar -> release stored state fields
        | Local stored ->
            Result.map
              (recycle (Memory.Uncounted bytes))
              (release stored state fields)
        | Returned when fields = [] ->
            Ok (recycle (Memory.singleOwner bytes) state)
        | Returned -> Error ())
  | _ -> Error ()

type counter = Root of int * rcKind | StringBuffer | BlobBuffer | IntBuffer

(* Each retain adds one owner even if we only know the incoming count
   symbolically. Match by SSA identity and representation. An unmatched
   release can destroy an alias, so it invalidates every pending pair.
   Ordinary field accesses cannot observe counts. Raw accesses can. *)
let cancelPairs readers instrs =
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
        | RefCountInc (reg, size, kind, _) -> retain reg (Root (size, kind))
        | RefCountDec (reg, size, kind, _) -> release reg (Root (size, kind))
        | RefCountIncString (Register reg) -> retain reg StringBuffer
        | RefCountDecString (Register reg) -> release reg StringBuffer
        | RefCountIncBlob (Register reg) -> retain reg BlobBuffer
        | RefCountDecBlob (Register reg) -> release reg BlobBuffer
        | RefCountIncInt (Register reg) -> retain reg IntBuffer
        | RefCountDecInt (Register reg) -> release reg IntBuffer
        | _ when R.is_empty pending -> next pending
        | Call (_, id, _, _, _) when F.mem id readers -> next pending
        | Mov _ | BinOp _ | UnaryOp _ | HeapLoad _ | HeapStore _ | HeapAlloc _
        | RecycleFixedBlock _ | RawAlloc _ | RawFree _ ->
            next pending
        | _ -> next R.empty)
  in
  let removed = scan R.empty Positions.empty 0 instrs in
  if Positions.is_empty removed then instrs
  else List.filteri (fun i _ -> not (Positions.mem i removed)) instrs

let privateGraph summaries cfg =
  let candidates, scalar = privateCandidates summaries cfg in
  let exposed = lazy (exposedValues summaries cfg) in
  let privateRoot reg = S.mem reg candidates in
  let step (live, emitted) instr =
    let keep live = Ok (live, instr :: emitted) in
    match instr with
    | HeapAlloc (reg, Memory.Counted (bytes, 1)) when privateRoot reg ->
        if R.mem reg live then Error ()
        else
          let root = { bytes; owners = 1; payload = Local Offsets.empty } in
          Ok
            ( R.add reg root live,
              if S.mem reg scalar then emitted
              else HeapAlloc (reg, Memory.Uncounted bytes) :: emitted )
    | Call (reg, id, _, _, _) when privateRoot reg -> (
        match freshStorage summaries id with
        | Some (Fixed bytes) when not (R.mem reg live) ->
            keep (R.add reg { bytes; owners = 1; payload = Returned } live)
        | _ -> Error ())
    | RefCountInc (reg, size, GenericHeap, _) when privateRoot reg -> (
        match R.find_opt reg live with
        | Some root when size = root.bytes ->
            Ok (R.add reg { root with owners = root.owners + 1 } live, emitted)
        | _ -> Error ())
    | HeapLoad (dest, parent, offset, typ) when privateRoot parent -> (
        (* A projection of another private allocation would introduce a new
           alias. Only allow reads that cannot expose one. *)
        match R.find_opt parent live with
        | Some { payload = Local fields; _ } -> (
            match Offsets.find_opt offset fields with
            | Some (Stored value) when S.mem parent scalar ->
                Ok (live, Mov (dest, value, typ) :: emitted)
            | Some (Stored _) -> keep live
            | Some (Private _)
              when (not (S.mem parent scalar))
                   && not (S.mem dest (Lazy.force exposed)) ->
                keep live
            | Some (Private _) | None -> Error ())
        | Some { payload = Returned; _ } -> keep live
        | None -> Error ())
    | HeapStore (parent, offset, src, _) when privateRoot parent -> (
        match R.find_opt parent live with
        | Some ({ payload = Local fields; _ } as root)
          when offset >= 0
               && offset mod 8 = 0
               && offset < root.bytes
               && not (Offsets.mem offset fields) -> (
            let store field =
              let fields = Offsets.add offset field fields in
              let live =
                R.add parent { root with payload = Local fields } live
              in
              if S.mem parent scalar then Ok (live, emitted) else keep live
            in
            match src with
            | Register child when privateRoot child ->
                if R.mem child live then store (Private child) else Error ()
            | _ -> store (Stored src))
        | _ -> Error ())
    | RefCountDec (reg, _, GenericHeap, metadata) when privateRoot reg -> (
        match Option.bind metadata (fun m -> m.Memory.releasePlan) with
        | Some plan -> drop scalar reg plan (live, emitted)
        | None -> Error ())
    | _ -> keep live
  in
  let equal a b =
    a.bytes = b.bytes && a.owners = b.owners
    &&
    match (a.payload, b.payload) with
    | Local x, Local y -> Offsets.equal ( = ) x y
    | Returned, Returned -> true
    | _ -> false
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
                  let instrs = List.rev reversed in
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

type tag = Equal of int64 | Different of int64

type known = {
  storage : storage;
  count : count;
  written : int;
  tag : tag option;
}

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

(* The tag check must read this root, with no possible intervening write.
   A negative test can narrow a two-case result on its fall-through edge. *)
let tagTest terminator reversed =
  match (terminator, reversed) with
  | ( Branch (Register condition, yes, no),
      BinOp
        (dest, ((Eq | Neq) as op), Register tag, Int64Const value, AST.TInt64)
      :: HeapLoad (tested, root, 0, _)
      :: _ )
    when yes <> no && condition = dest && tag = tested ->
      Some (root, (if op = Eq then yes else no), value)
  | _ -> None

let dropPayload = function
  | RefCountDec
      ( reg,
        size,
        GenericHeap,
        Some
          {
            Memory.releasePlan =
              Some (Memory.RootRelease (bytes, Memory.GenericHeap, payload));
            _;
          } )
    when size = bytes ->
      Some (reg, payload)
  | _ -> None

let retained child plan instr =
  match (plan, instr) with
  | ( Memory.RootRelease (size, Memory.GenericHeap, _),
      RefCountInc (r, bytes, GenericHeap, _) )
  | ( Memory.RootRelease (size, Memory.TaggedList, _),
      RefCountInc (r, bytes, TaggedList, _) )
  | ( Memory.RootRelease (size, Memory.DictHeap, _),
      RefCountInc (r, bytes, DictHeap, _) ) ->
      child = r && size = bytes
  | ( Memory.DynamicBufferRelease Memory.DynamicStringBuffer,
      RefCountIncString (Register r) )
  | ( Memory.DynamicBufferRelease Memory.DynamicBlobBuffer,
      RefCountIncBlob (Register r) )
  | ( Memory.DynamicBufferRelease Memory.DynamicIntBuffer,
      RefCountIncInt (Register r) ) ->
      child = r
  | _ -> false

type finalDrop = Empty | Transfer | Dynamic

(* A last owner can give its sole managed field to a projection. For
   Ok(pair) -> pair, the load stays but the parent's pending release and
   the child's retain cancel. Every possible variant must agree. *)
let finalDrop reg tag reversed payload =
  let action = function
    | [] -> Empty
    | [ Memory.FieldRelease (off, plan) ] -> (
        match reversed with
        | inc :: HeapLoad (child, parent, offset, _) :: _
          when parent = reg && off = offset && retained child plan inc ->
            Transfer
        | _ -> Dynamic)
    | _ -> Dynamic
  in
  match payload with
  | Memory.FixedBlockPayloadRelease (_, fields) -> action fields
  | Memory.BoxedSumPayloadRelease (_, [], []) -> Empty
  | Memory.BoxedSumPayloadRelease (_, _, variants) -> (
      let possible (variant : Memory.rcBoxedSumVariantRelease) =
        match tag with
        | None -> true
        | Some (Equal value) -> Int64.of_int variant.Memory.tag = value
        | Some (Different value) -> Int64.of_int variant.Memory.tag <> value
      in
      match List.filter possible variants with
      | [] -> Dynamic
      | active :: rest ->
          let result = action active.Memory.fieldReleases in
          if List.for_all (fun v -> action v.Memory.fieldReleases = result) rest
          then result
          else Dynamic)
  | _ -> Dynamic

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
        | _ -> (
            match dropPayload instr with
            | Some (reg, Memory.BoxedSumPayloadRelease _)
            | Some (reg, Memory.FixedBlockPayloadRelease (_, ([] | [ _ ]))) ->
                S.add reg regs
            | _ -> regs))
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
        | Call (_, id, args, _, _) ->
            foldExposedArguments summaries id args expose state
        | _ -> Facts.foldInstrUses expose state instr
      in
      let known =
        match instr with
        | HeapStore (reg, 0, _, _) when R.mem reg known ->
            R.update reg
              (Option.map (fun (root : known) -> { root with tag = None }))
              known
        | _ -> known
      in
      let known =
        match allocation summaries instr with
        | Some (reg, storage) when S.mem reg tracked && offset storage <= 8192
          ->
            R.add reg
              { storage; count = Exact 1; written = 1; tag = None }
              known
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
          | Some { storage = Fixed size; count = Exact 1; tag; _ }
            when storage = Fixed size && change = -1 -> (
              let recycle reversed =
                ( R.remove reg known,
                  emit (RecycleFixedBlock (reg, size)) { emitted with reversed }
                )
              in
              let action =
                match dropPayload instr with
                | Some (_, payload) ->
                    finalDrop reg tag emitted.reversed payload
                | None -> Dynamic
              in
              match (action, emitted.reversed) with
              | Empty, reversed -> recycle reversed
              | Transfer, _ :: reversed -> recycle reversed
              | _ -> ordinary state instr)
          | _ -> ordinary state instr)
      | None -> ordinary state instr
    in
    let run next entry block =
      let output =
        { reversed = []; initialCounts = R.empty; local = S.empty; next }
      in
      let known, output = List.fold_left step (entry, output) block.instrs in
      let tested =
        if R.is_empty known then None
        else tagTest block.terminator output.reversed
      in
      let reversed = R.fold publish known output in
      let after =
        R.map (fun root -> { root with written = minimum root.count }) known
      in
      (after, finish reversed, reversed.next, tested)
    in
    (* SSA identity and storage must agree. Keep the weakest guaranteed
       owner count at a join and revisit successors whenever it decreases. *)
    let intersect left right =
      R.merge
        (fun _ x y ->
          match (x, y) with
          | Some a, Some b when a = b -> x
          | Some a, Some b when a.storage = b.storage ->
              let count =
                if a.count = b.count then a.count
                else AtLeast (min (minimum a.count) (minimum b.count))
              in
              let tag = if a.tag = b.tag then a.tag else None in
              Some { storage = a.storage; count; written = minimum count; tag }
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
            let after, instrs, next, tested = run next entry block in
            let pending =
              List.fold_left
                (fun work next ->
                  let edge =
                    match tested with
                    | Some (reg, equal, value) ->
                        let tag =
                          Some
                            (if equal = next then Equal value
                             else Different value)
                        in
                        R.update reg
                          (Option.map (fun (root : known) -> { root with tag }))
                          after
                    | None -> after
                  in
                  (next, edge) :: work)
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

(* The complete entry path is a single load and return. A managed result
   might require a retain, and even a scalar accessor with other instructions
   might have bounds checks or ownership effects. *)
let resultOf summaries func =
  match func.returnType with
  | AST.TString | AST.TTuple _ | AST.TRecord _ | AST.TSum _ ->
      Option.map (fun storage -> Fresh storage) (freshResult summaries func)
  | typ when EscapeAnalysisFacts.isScalarType typ -> (
      match
        (func.typedParams, LabelMap.find_opt func.cfg.entry func.cfg.blocks)
      with
      | ( [ { reg; typ = AST.TRecord _ | AST.TTuple _ } ],
          Some
            {
              instrs = [ HeapLoad (dest, arg, offset, _) ];
              terminator = Ret (Register returned);
              _;
            } )
        when dest = returned && arg = reg ->
          Some (Projection offset)
      | _ -> None)
  | _ -> None

let exposeProjections summaries block =
  let project = function
    | Call (result, id, [ Register arg ], _, typ) as instr -> (
        match returnFact summaries id with
        | Some (Projection offset) -> HeapLoad (result, arg, offset, Some typ)
        | Some (Fresh _) | None -> instr)
    | instr -> instr
  in
  { block with instrs = List.map project block.instrs }

let optimize summaries func =
  let blocks = LabelMap.map (exposeProjections summaries) func.cfg.blocks in
  let cfg = privateGraph summaries { func.cfg with blocks } in
  let simplify block =
    let instrs = cancelPairs summaries.readers block.instrs in
    if instrs == block.instrs then block else { block with instrs }
  in
  let cfg = { cfg with blocks = LabelMap.map simplify cfg.blocks } in
  let cfg = defer summaries cfg in
  { func with cfg }

(* Infer fresh results only after constant propagation. A concat whose inputs
   fold to literals may return an immortal symbol instead of a fresh buffer.
   Functions in the same batch call only earlier batches or their SCC peers. *)
let optimizeBatch summaries functions =
  let summaries = inferBorrows summaries functions in
  let results =
    List.fold_left
      (fun facts func ->
        match resultOf summaries func with
        | Some fact -> FunctionIdMap.add func.id fact facts
        | None -> facts)
      summaries.results functions
  in
  (List.map (optimize summaries) functions, { summaries with results })
