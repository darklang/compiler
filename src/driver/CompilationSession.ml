(* CompilationSession.ml - Keep program artifacts local and share only prepared library code. *)
module C = CompilationCacheIdentity
module Memo = CompilationMemo

let token () = Obj.repr (ref ())

let table (key : _ C.comparer) =
  Memo.create ~hash:key.C.getHashCode ~equal:key.C.equals

let scoped (key : _ C.comparer) =
  Memo.create
    ~hash:(fun (_, input) -> key.C.getHashCode input)
    ~equal:(fun (ctx, input) (other, candidate) ->
      ctx == other && key.C.equals input candidate)

(* The physical identity of a finalized function includes its literal bits,
   helper remapping and pruned register saves. Names only select buckets. *)
let codeTable () =
  Memo.create
    ~hash:(fun (_, (func : LIR.functionDef), target, options) ->
      Hashtbl.hash (func.LIR.name, target, options))
    ~equal:(fun (ctx, func, target, options) (other, body, arch, config) ->
      ctx == other && func == body && target = arch && options = config)

let parts () = Memo.create ~hash:Hashtbl.hash ~equal:( == )

module Instructions = Hashtbl.Make (struct
  type t = Symbolic.instr list

  let hash = Hashtbl.hash
  let equal = ( == )
end)

(* A library lasts for one loaded stdlib. A specialization, remapped body
   or user function with the same ordinal cannot populate its tables. *)
type library = {
  versions : C.functionSummary FunctionIdMap.t;
  code :
    ( Obj.t
      * LIR.functionDef
      * ARM64.targetConfig
      * ARM64CodeGenTypes.codeGenOptions,
      (Symbolic.instr list, string) result )
    Memo.t;
  instructions : unit Instructions.t;
  chunks : (Symbolic.instr list, ARM64_Encoding.preparedChunk) Memo.t;
}

let library versions =
  {
    versions;
    code = codeTable ();
    instructions = Instructions.create 64;
    chunks = parts ();
  }

let owns library (func : LIR.functionDef) =
  match FunctionIdMap.tryFind func.LIR.id library.versions with
  | Some { C.version = Some version; _ } -> version.C.body == func
  | Some { C.version = None; _ } | None -> false

let independent = token ()

class compilationSession ?library ?(collectCodegenMetrics = false) () =
  let anf = scoped C.anfDependencyKeyComparer in
  let compiled = scoped C.compiledDependencyConfigComparer in
  let refined = table C.callAwareLirFunctionKeyComparer in
  let finalized = table C.finalizedArm64LirFunctionKeyComparer in
  let metadata = scoped C.arm64MetadataGroupKeyComparer in
  let groups = scoped C.arm64FunctionGroupKeyComparer in
  let code = codeTable () in
  let helpers = scoped C.arm64HelperCacheKeyComparer in
  let chunks = parts () and chunkGroups = parts () in
  let releases =
    Memo.create
      ~hash:(fun (static, key, _) -> Hashtbl.hash (static, key))
      ~equal:(fun (static, key, plan) (other, name, candidate) ->
        static = other && key = name && (plan == candidate || plan = candidate))
  in
  let x64 = Memo.create ~hash:Hashtbl.hash ~equal:( = ) in
  let arm64CodegenMetrics = ref [] in
  let arm64LirOpMetrics = Hashtbl.create 16 in
  let arm64CodegenHitCount = ref 0 and arm64CodegenMissCount = ref 0 in
  object
    val mutable disposed = false

    method encodeX64Instruction instruction =
      (* Relative targets are patched after assembly and do not affect encoding.
     Templates stay unpatched; the resolver copies them into each executable. *)
      let key =
        (match instruction with
        | X86_64.CALL _ -> X86_64.CALL ""
        | X86_64.JMP _ -> X86_64.JMP ""
        | X86_64.Jcc (condition, _) -> X86_64.Jcc (condition, "")
        | X86_64.LEA_rip (register, _) -> X86_64.LEA_rip (register, "")
        | other -> other)
        [@warning "-4"]
      in
      Memo.getOrCompute x64 key (fun () ->
          X86_64_Encoding.encodeInstruction key)

    method convertAnfDependencies (contextIdentity : Obj.t)
        (key : C.anfDependencyKey)
        (convert : unit -> (AST_to_ANF.functionConversion, string) result) =
      Memo.getOrCompute anf (contextIdentity, key) (fun () ->
          Result.map (fun converted -> (converted, token ())) (convert ()))

    method compileDependencies (dependencyIdentity : Obj.t)
        (config : C.compiledDependencyConfig)
        (compile :
          unit ->
          ( LIR.functionDef list * C.functionSummary FunctionIdMap.t,
            string )
          result) =
      Memo.getOrCompute compiled (dependencyIdentity, config) compile

    method arm64LirOpExpansionRecorder :
        ARM64CodeGenTypes.lirOpExpansionRecorder option =
      if disposed || not collectCodegenMetrics then None
      else
        Some
          (fun functionName
            opcode
            detail
            symbolicInstructionCount
            elapsedTicks
          ->
            let key = (functionName, opcode, detail) in
            let occurrences, instructions, ticks =
              Option.value ~default:(0, 0, 0L)
                (Hashtbl.find_opt arm64LirOpMetrics key)
            in
            Hashtbl.replace arm64LirOpMetrics key
              ( occurrences + 1,
                instructions + symbolicInstructionCount,
                Int64.add ticks elapsedTicks ))

    method refineArm64LirFunction base callees
        (refine : unit -> LIR.functionDef) =
      Memo.getOrCompute refined { C.base; callees } refine

    method finalizeArm64LirFunction base helperIds
        (finalize : unit -> LIR.functionDef) =
      Memo.getOrCompute finalized { C.base; helperIds } finalize

    method arm64MetadataGroup (contextIdentity : Obj.t) functions
        (summarize : unit -> ARM64CodeGenTypes.arm64ProgramMetadata) =
      Memo.getOrCompute metadata (contextIdentity, { C.functions }) summarize

    method codegenFunctionGroup (contextIdentity : Obj.t) target
        (options : ARM64CodeGenTypes.codeGenOptions) functions
        (generate :
          unit -> (Backend_Arm64_CodeGen.generatedChunk list, string) result) =
      Memo.getOrCompute groups
        (contextIdentity, { C.functions; target; options })
        generate

    method arm64ReleasePlanSummary (includeStaticRootDependencies : bool)
        (releasePlanCacheKey : string) (releasePlan : MemoryModel.rcReleasePlan)
        (generate : unit -> LIR.arm64ReleasePlanSummary) =
      Memo.getOrCompute releases
        (includeStaticRootDependencies, releasePlanCacheKey, releasePlan)
        generate

    method codegenFunction (contextIdentity : Obj.t)
        (target : ARM64.targetConfig)
        (options : ARM64CodeGenTypes.codeGenOptions) (func : LIR.functionDef)
        (generate : unit -> (Symbolic.instr list, string) result) =
      if disposed then generate ()
      else
        let planned =
          Option.fold ~none:false
            ~some:(fun facts ->
              MemoryPlanning.SemanticTypeSet.is_empty facts.LIR.rawSlotInitTypes
              || Option.is_some facts.LIR.arm64RawSlotInitRetainTargets)
            func.LIR.codegenFacts
        in
        let context = if planned then independent else contextIdentity in
        let shared =
          match library with
          | Some lib when planned && owns lib func -> Some lib
          | Some _ | None -> None
        in
        let entries = match shared with Some lib -> lib.code | None -> code in
        let compute () =
          incr arm64CodegenMissCount;
          let timer =
            if collectCodegenMetrics then Some (Mtime_clock.elapsed_ns ())
            else None
          in
          let result = generate () in
          (match timer with
          | Some timer ->
              let elapsed = Int64.sub (Mtime_clock.elapsed_ns ()) timer in
              let lirInstructionCount =
                LIR.LabelMap.fold
                  (fun _ (block : LIR.basicBlock) count ->
                    count + List.length block.LIR.instrs + 1)
                  func.LIR.cfg.LIR.blocks 0
              in
              let symbolicInstructionCount =
                match result with
                | Ok instructions -> List.length instructions
                | Error _ -> 0
              in
              let metric =
                {
                  CompilerOptions.functionName = func.LIR.name;
                  elapsed;
                  lirInstructionCount;
                  symbolicInstructionCount;
                }
              in
              arm64CodegenMetrics := metric :: !arm64CodegenMetrics
          | None -> ());
          (match (shared, result) with
          | Some lib, Ok instructions ->
              Instructions.replace lib.instructions instructions ()
          | None, _ | Some _, Error _ -> ());
          result
        in
        let hits = Memo.hits entries in
        let result =
          Memo.getOrCompute entries (context, func, target, options) compute
        in
        if Memo.hits entries <> hits then incr arm64CodegenHitCount;
        result

    method arm64Helpers (contextIdentity : Obj.t) target
        (options : ARM64CodeGenTypes.codeGenOptions)
        (helperKey : Backend_Arm64_CodeGen.helperCacheKey)
        (generate : unit -> Symbolic.instr list) =
      let context =
        if
          helperKey.Backend_Arm64_CodeGen.recursiveReleaseTypes = []
          && helperKey.Backend_Arm64_CodeGen.closureCaptureTypes = []
        then independent
        else contextIdentity
      in
      Memo.getOrCompute helpers
        (context, { C.target; options; helper = helperKey })
        generate

    method prepareArm64EmissionChunk (instructions : Symbolic.instr list)
        (prepare : unit -> ARM64_Encoding.preparedChunk) =
      let entries =
        match library with
        | Some lib
          when (not disposed) && Instructions.mem lib.instructions instructions
          ->
            lib.chunks
        | Some _ | None -> chunks
      in
      Memo.getOrCompute entries instructions prepare

    method prepareArm64EmissionChunkGroup
        (instructionParts : Symbolic.instr list list)
        (prepare : unit -> ARM64_Encoding.preparedChunk) =
      Memo.getOrCompute chunkGroups instructionParts prepare

    method cachedArm64EmissionChunkCount =
      Memo.count chunks + Memo.count chunkGroups

    method arm64CodegenHitCount = !arm64CodegenHitCount
    method arm64CodegenMissCount = !arm64CodegenMissCount
    method cachedAnfDependencyCount = Memo.count anf
    method anfDependencyHitCount = Memo.hits anf
    method anfDependencyMissCount = Memo.misses anf
    method cachedCompiledDependencyCount = Memo.count compiled
    method compiledDependencyHitCount = Memo.hits compiled
    method compiledDependencyMissCount = Memo.misses compiled
    method cachedArm64MetadataGroupCount = Memo.count metadata
    method arm64MetadataGroupHitCount = Memo.hits metadata
    method arm64MetadataGroupMissCount = Memo.misses metadata
    method cachedArm64FunctionGroupCount = Memo.count groups
    method arm64FunctionGroupHitCount = Memo.hits groups
    method arm64FunctionGroupMissCount = Memo.misses groups
    method cachedArm64HelperCount = Memo.count helpers
    method arm64HelperHitCount = Memo.hits helpers
    method arm64HelperMissCount = Memo.misses helpers
    method cachedArm64ReleasePlanSummaryCount = Memo.count releases
    method arm64ReleasePlanSummaryHitCount = Memo.hits releases
    method arm64ReleasePlanSummaryMissCount = Memo.misses releases
    method cachedArm64FunctionCount = Memo.count code
    method arm64CodegenMetrics = List.rev !arm64CodegenMetrics

    method arm64LirOpMetrics =
      Hashtbl.to_seq arm64LirOpMetrics
      |> List.of_seq
      |> List.sort (fun (a, _) (b, _) -> compare a b)
      |> List.map
           (fun
             ( (functionName, opcode, detail),
               (occurrences, symbolicInstructionCount, elapsed) )
           ->
             {
               CompilerOptions.functionName;
               opcode;
               detail;
               occurrences;
               symbolicInstructionCount;
               elapsed;
             })

    method dispose =
      disposed <- true;
      arm64CodegenMetrics := [];
      Hashtbl.reset arm64LirOpMetrics;
      Memo.dispose anf;
      Memo.dispose compiled;
      Memo.dispose refined;
      Memo.dispose finalized;
      Memo.dispose metadata;
      Memo.dispose groups;
      Memo.dispose code;
      Memo.dispose helpers;
      Memo.dispose chunks;
      Memo.dispose chunkGroups;
      Memo.dispose releases;
      Memo.dispose x64
  end
