[@@@warning "-42"]

(* X64Functions.ml - Lower allocated LIR functions with target frame and return conventions. *)
open X64Operands
open X64Printing
open X64Frames
open X64CodeGenTypes
open X64Blocks

(* Translate a LIR function to x86-64 instructions. *)
(* [profileIds] gives each profiled fn's id when the program is built with
   --profile (X64Profile). *)
let translateFunction ?(os = Platform.Linux) ?(destructionHelper = false)
    enableLeakCheck profileIds recordRegistry sumShapeRegistry functionNames
    (func : LIR.functionDef) =
  let profile = Option.is_some profileIds in
  let profileId =
    Option.bind profileIds (StringOrder.Map.find_opt func.LIR.name)
  in
  let epilogueLabel = "_epilogue_" ^ func.LIR.name in
  let frameless =
    destructionHelper && func.LIR.stackSize = 0 && func.LIR.usedCalleeSaved = []
  in
  let prologue =
    if frameless then [] else genPrologue func.LIR.stackSize func.LIR.usedCalleeSaved
  in
  (* Float parameter setup: the register allocator inserts FMov instructions
    at the start of the entry block (e.g., "D1 <- FMov(D0)"). These are
    handled by the FMov case in translateInstr. No extra codegen needed. *)
  let translateBlocks blocks =
    let ctx =
      {
        functionName = func.LIR.name;
        stackSize = func.LIR.stackSize;
        usedCalleeSaved = func.LIR.usedCalleeSaved;
        enableLeakCheck;
        profile;
        profiledFn = Option.is_some profileId;
        recordRegistry;
        sumShapeRegistry;
        functionNames;
      }
    in
    let rec loop acc blocks =
      match blocks with
      | [] -> Ok (List.rev acc |> List.concat)
      | block :: rest -> (
          let nextBlock =
            match rest with [] -> None | next :: _ -> Some next
          in
          match translateBlock os ctx epilogueLabel nextBlock block with
          | Error e -> Error e
          | Ok instrs -> loop (instrs :: acc) rest)
    in
    loop [] blocks
  in
  (* Layout blocks into deterministic fallthrough chains before translation. *)
  let allBlocksResult =
    LIR.layoutBlocks func.LIR.cfg
    |> Result.map_error (fun e ->
        "x64 codegen: function " ^ func.LIR.name ^ ": " ^ e)
  in
  let translateBody blocks =
    let earlyReturn =
      if destructionHelper || profile || func.LIR.name = "_start" then None
      else LoopEntryReturn.split Platform.X86_64 blocks
    in
    let prefix, blocks =
      match earlyReturn with
      | None -> ([], blocks)
      | Some { LoopEntryReturn.test; result; blocks } ->
          let check = lirRegToX86 test in
          let value = lirRegToX86 result in
          let framed = ".Lframed." ^ func.LIR.name in
          let open X86_64 in
          ( [ TEST_reg (check, check); Jcc (NE, framed) ]
            @ (if value = RAX then [] else [ MOV_reg (RAX, value) ])
            @ [ RET; Label framed ],
            blocks )
    in
    translateBlocks blocks |> Result.map (fun body -> (prefix, body))
  in
  match Result.bind allBlocksResult translateBody with
  | Error e -> Error e
  | Ok (earlyReturn, blockInstrs) ->
      (* Heap initialization for _start only. *)
      let heapInit =
        if func.LIR.name = "_start" then
          genHeapInit ~os ()
          @ (match os with
            | Platform.Linux -> X64Process.generateTerminalSignals ()
            | Platform.MacOS -> [])
          @ if profile then X64Profile.startHook () else []
        else []
      in
      let entryHook, exitHook =
        match profileId with
        | None -> ([], [])
        | Some id ->
            ( (X64Profile.entryHook id
              @
              match List.assoc_opt func.LIR.name X64Profile.inputReaders with
              | Some input -> X64Profile.inputHook input
              | None -> []),
              X64Profile.exitHook )
      in
      let funcLabel =
        let label = X86_64.Label func.LIR.name in
        if destructionHelper then [ label ]
        else [ X64ClosureReferenceCounts.payloadMarker func; label ]
      in
      (* Generate leak check report for _start exit. *)
      let leakReport =
        if func.LIR.name = "_start" && enableLeakCheck then
          genLeakCheckReport ()
        else []
      in
      let epilogue =
        [ X86_64.Label epilogueLabel ]
        @ exitHook
        @ (if frameless then [] else genEpilogue func.LIR.stackSize func.LIR.usedCalleeSaved)
        @
        if func.LIR.name = "_start" then
          (* _start: report leaks then exit(0). *)
          leakReport @ loadImm64 X86_64.RDI 0L
          @ (if profile then X64Profile.finishHook () else [])
          @ [ X86_64.CALL terminalRestoreLabel ]
          @ genExitSyscall
        else [ X86_64.RET ]
      in
      (* The root frame terminates the normal frame-pointer chain. This lets
     CLI helpers recover process arguments from a known stack-relative
     address without reserving R13 for the lifetime of the program. *)
      let rootFrameInit =
        if func.LIR.name = "_start" then X64Process.generateStartupStack os
        else []
      in
      Ok
        (funcLabel @ rootFrameInit @ earlyReturn @ prologue @ heapInit @ entryHook
       @ blockInstrs @ epilogue)
