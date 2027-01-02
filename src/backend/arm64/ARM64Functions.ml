(* ARM64Functions.ml - Lower allocated LIR functions with target frame and return conventions. *)
[@@@warning "-4"]

open ARM64CodeGenTypes
open HeapAllocation
open LeakAccounting
open ARM64Frames
open ARM64Blocks
open ProcessLifecycle

(*
   Convert LIR function to ARM64 instructions with prologue and epilogue
   Generate epilogue label for this function (passed to convertCFG for Ret terminators)
   Create function-specific context with stack info for tail call epilogue generation
   Convert CFG to ARM64 instructions
   Generate prologue (save FP/LR, allocate stack)
   Generate heap initialization for _start only
   Shared cold path for allocation overflow in this function.
   Generate epilogue (deallocate stack, restore FP/LR, return or exit)
   For _start, exit instead of return
   Remove RET
   Add function entry label (for BL to branch to)
   Terminate _start's frame-pointer chain so CLI helpers can recover
   argv/envp from the original stack without reserving X18.
   Parameter stack stores and parallel register moves are already the first
   instructions in the allocated CFG entry block.
   Keep the epilogue immediately after the CFG so its final Ret terminator
   can fall through. The terminating epilogue makes the overflow trap a
   cold out-of-line block reached only by explicit allocation branches.
*)
let convertBody ~runtimeHelper heapOverflowTrapBody (ctx : codeGenContext)
    (func : LIR.functionDef) =
  let epilogueLabel = "_epilogue_" ^ func.LIR.name in
  let overflowLabel = heapOverflowLabelPrefix ^ func.LIR.name in
  let needsHeapOverflowTrap =
    LIR.LabelMap.exists
      (fun _ (block : LIR.basicBlock) ->
        List.exists
          (function
            | LIR.HeapAlloc _ | LIR.RawAlloc _ | LIR.MappedAlloc _
            | LIR.MappedFree _ ->
                true
            | _ -> false)
          block.LIR.instrs)
      func.LIR.cfg.LIR.blocks
  in
  let usedCalleeSavedF =
    Option.map
      (fun facts -> facts.LIR.arm64UsedCalleeSavedF)
      func.LIR.codegenFacts
    |> Option.value ~default:[]
  in
  let funcCtx =
    {
      ctx with
      functionName = func.LIR.name;
      rawSlotInitRetainTargets =
        Option.bind func.LIR.codegenFacts (fun facts ->
            facts.LIR.arm64RawSlotInitRetainTargets);
      stackSize = func.LIR.stackSize;
      usedCalleeSaved = func.LIR.usedCalleeSaved;
      usedCalleeSavedF;
      heapOverflowLabel = overflowLabel;
    }
  in
  match convertCFG funcCtx epilogueLabel func.LIR.cfg with
  | Error error -> Error error
  | Ok cfgInstructions ->
      (* These leaf accessors neither call out nor use the frame register. *)
      let ordinary reg =
        reg <> Symbolic.SP && reg <> Symbolic.X29 && reg <> Symbolic.X30
      in
      let frameless =
        (not runtimeHelper) && func.LIR.name <> "_start"
        && (not (profiling ctx))
        && func.LIR.stackSize = 0
        && func.LIR.usedCalleeSaved = []
        && usedCalleeSavedF = []
        && LIR.LabelMap.cardinal func.LIR.cfg.LIR.blocks = 1
        && List.for_all
             (function
               | Symbolic.Label _ -> true
               | Symbolic.MOV_reg (dest, src)
               | Symbolic.ADD_imm (dest, src, _)
               | Symbolic.LDR (dest, src, _)
               | Symbolic.LDRB_imm (dest, src, _) ->
                   ordinary dest && ordinary src
               | Symbolic.LDR_index (dest, base, index)
               | Symbolic.LDRB (dest, base, index) ->
                   ordinary dest && ordinary base && ordinary index
               | _ -> false)
             cfgInstructions
        && LIR.LabelMap.for_all
             (fun _ block -> block.LIR.terminator = LIR.Ret)
             func.LIR.cfg.LIR.blocks
      in
      let prologue =
        if frameless then []
        else
          generatePrologue func.LIR.usedCalleeSaved usedCalleeSavedF
            func.LIR.stackSize
      in
      let heapInit =
        if func.LIR.name = "_start" then
          generateHeapInit ctx.target
          @ ProcessLifecycle.generateTerminalSignals ctx.target
          @ if profiling ctx then ARM64Profile.startHook else []
        else []
      in
      let entryHook, exitHook =
        match profileId funcCtx with
        | None -> ([], [])
        | Some id ->
            ( (ARM64Profile.entryHook id
              @
              match List.assoc_opt func.LIR.name ProfiledFns.inputReaders with
              | Some input -> ARM64Profile.inputHook input
              | None -> []),
              ARM64Profile.exitHook )
      in
      let heapOverflowTrap =
        if needsHeapOverflowTrap then
          generateHeapOverflowTrapBlock heapOverflowTrapBody overflowLabel
        else []
      in
      let epilogueLabelInstructions =
        [ Symbolic.Label ("_epilogue_" ^ func.LIR.name) ] @ exitHook
      in
      let epilogue =
        if func.LIR.name = "_start" then
          let leakCheckReport = generateLeakCheckReport ctx in
          (generateEpilogue func.LIR.usedCalleeSaved usedCalleeSavedF
             func.LIR.stackSize
          |> List.filter (function Symbolic.RET -> false | _ -> true))
          @ leakCheckReport
          @ (if profiling ctx then ARM64Profile.finishHook else [])
          @ runtimeInstrs (PrintAndExit.generateExit ctx.target)
        else if frameless then [ Symbolic.RET ]
        else
          generateEpilogue func.LIR.usedCalleeSaved usedCalleeSavedF
            func.LIR.stackSize
      in
      let rootFrameInit =
        if func.LIR.name = "_start" then
          [
            Symbolic.MOVZ (Symbolic.X29, 0, 0);
            Symbolic.MOVZ (Symbolic.X25, 0, 0);
          ]
          @ generateStartupStack ctx.target
        else []
      in
      Ok
        (rootFrameInit @ prologue @ heapInit @ entryHook @ cfgInstructions
       @ epilogueLabelInstructions @ epilogue @ heapOverflowTrap
        @
        if func.LIR.name = "_start" then
          ProcessLifecycle.generateTerminalRuntime ctx.target
        else [])

let convertFunction ?(runtimeHelper = false) heapOverflowTrapBody
    (ctx : codeGenContext) (func : LIR.functionDef) =
  let functionEntryLabel =
    let entry = Symbolic.Label func.LIR.name in
    if runtimeHelper || func.LIR.name = "_start" then [ entry ]
    else
      (* The process starts at the first word of the text segment.
         All callable functions store the closure payload size just
         before their entry label. *)
      let payloadSize =
        let facts =
          match func.LIR.codegenFacts with
          | Some facts -> facts
          | None -> LIR.analyzeFunctionCodegenFacts func
        in
        Option.value facts.LIR.closurePayloadSizeFromParams ~default:8
      in
      [ Symbolic.ClosurePayloadSize payloadSize; entry ]
  in
  let lookup =
    if runtimeHelper || func.LIR.name = "_start" || profiling ctx then None
    else ARM64FloatLookup.lower func.LIR.cfg
  in
  match lookup with
  | Some body -> Ok (functionEntryLabel @ body)
  | None ->
      convertBody ~runtimeHelper heapOverflowTrapBody ctx func
      |> Result.map (fun body -> functionEntryLabel @ body)
