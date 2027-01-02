(* Backend_Arm64_CodeGen.ml - Assemble planned function and runtime-helper instruction chunks. *)
[@@@warning "-4-30"]

open ARM64CodeGenTypes
open HeapAllocation
open ARM64ListReferenceCounts
open ARM64ClosureReferenceCounts
open ARM64ReleaseSelection
open ARM64DictReferenceCounts
open GenericReferenceCounts
open ProcessLifecycle
open ARM64Functions
open Peephole
open ReleasePlanSummary

type assembled = {
  final : ARM64CalleeClobbers.prepared;
  symbols : (AST.functionId * string) list;
  instructions : Symbolic.instr list;
  template : ARM64_Encoding.preparedChunk;
}

type releaseHelper = {
  size : int;
  plan : MemoryModel.rcReleasePlan;
  code : Symbolic.instr list;
}

type library = {
  architecture : ARM64.targetConfig;
  flags : codeGenOptions;
  objects : assembled FunctionIdMap.t;
  releaseHelpers : releaseHelper StringOrder.Map.t;
}

type chunk = Local of Symbolic.instr list | Library of assembled

type generatedProgram = {
  chunks : chunk list;
  functionNames : StringOrder.Set.t;
}

let instructions = function
  | Local code -> code
  | Library body -> body.instructions

let preparedChunks program =
  List.map
    (function
      | Library body -> body.template
      | Local code -> ARM64_Encoding.prepareSymbolicChunk code)
    program.chunks

let instructionChunks program = List.map instructions program.chunks
let generatedProgramFunctionNames (program : generatedProgram) =
  program.functionNames

let generatedProgramInstructions program =
  List.concat_map instructions program.chunks

let releaseKindDescription kind =
  StructuralValue.Union
    ( (match kind with
      | MemoryModel.GenericHeap -> "GenericHeap"
      | MemoryModel.StreamHeap -> "StreamHeap"
      | MemoryModel.TaggedList -> "TaggedList"
      | MemoryModel.DictHeap -> "DictHeap"
      | MemoryModel.ClosureHeap -> "ClosureHeap"),
      [] )

let releaseOperationDescription = function
  | MemoryModel.FixedSizeRoot (size, kind) ->
      StructuralValue.Union
        ( "FixedSizeRoot",
          [
            StructuralValue.Scalar (string_of_int size);
            releaseKindDescription kind;
          ] )
  | MemoryModel.DynamicStringBuffer ->
      StructuralValue.Union ("DynamicStringBuffer", [])
  | MemoryModel.DynamicBlobBuffer ->
      StructuralValue.Union ("DynamicBlobBuffer", [])
  | MemoryModel.DynamicIntBuffer ->
      StructuralValue.Union ("DynamicIntBuffer", [])

let rec releasePlanDescription = function
  | MemoryModel.NoReleasePlan -> StructuralValue.Union ("NoReleasePlan", [])
  | MemoryModel.DynamicBufferRelease operation ->
      StructuralValue.Union
        ("DynamicBufferRelease", [ releaseOperationDescription operation ])
  | MemoryModel.RecursiveRelease typ ->
      StructuralValue.Union
        ("RecursiveRelease", [ StructuralFormat.semanticValue typ ])
  | MemoryModel.RootRelease (size, kind, payload) ->
      StructuralValue.Union
        ( "RootRelease",
          [
            StructuralValue.Scalar (string_of_int size);
            releaseKindDescription kind;
            releasePayloadDescription payload;
          ] )

and releasePayloadDescription = function
  | MemoryModel.NoPayloadRelease ->
      StructuralValue.Union ("NoPayloadRelease", [])
  | MemoryModel.FixedBlockPayloadRelease (size, fields) ->
      StructuralValue.Union
        ( "FixedBlockPayloadRelease",
          [
            StructuralValue.Scalar (string_of_int size);
            StructuralValue.Sequence (List.map releaseFieldDescription fields);
          ] )
  | MemoryModel.BoxedSumPayloadRelease (size, fields, variants) ->
      StructuralValue.Union
        ( "BoxedSumPayloadRelease",
          [
            StructuralValue.Scalar (string_of_int size);
            StructuralValue.Sequence (List.map releaseFieldDescription fields);
            StructuralValue.Sequence
              (List.map
                 (fun (variant : MemoryModel.rcBoxedSumVariantRelease) ->
                   StructuralValue.Record
                     [
                       ( "Tag",
                         StructuralValue.Scalar
                           (string_of_int variant.MemoryModel.tag) );
                       ( "FieldReleases",
                         StructuralValue.Sequence
                           (List.map releaseFieldDescription
                              variant.MemoryModel.fieldReleases) );
                     ])
                 variants);
          ] )
  | MemoryModel.TaggedListPayloadRelease element ->
      StructuralValue.Union
        ("TaggedListPayloadRelease", [ releasePlanDescription element ])
  | MemoryModel.DictPayloadRelease (key, value) ->
      StructuralValue.Union
        ( "DictPayloadRelease",
          [ releasePlanDescription key; releasePlanDescription value ] )
  | MemoryModel.ClosurePayloadRelease fields ->
      StructuralValue.Union
        ( "ClosurePayloadRelease",
          [ StructuralValue.Sequence (List.map releaseFieldDescription fields) ]
        )

and releaseFieldDescription (MemoryModel.FieldRelease (offset, plan)) =
  StructuralValue.Union
    ( "FieldRelease",
      [
        StructuralValue.Scalar (string_of_int offset);
        releasePlanDescription plan;
      ] )

(* the block routines are only emitted when something calls them *)
let callsBlockRoutine = function
  | Symbolic.BL label ->
      label = blockAllocLabel || label = blockFreeLabel
      || label = bufferRecycleLabel
  | _ -> false

let functionContext target options releaseTypes closureCaptureTypes
    lirOpExpansionRecorder functions =
  let helperIds =
    List.fold_left
      (fun ids (func : LIR.functionDef) ->
        let localIds =
          Option.map
            (fun facts -> facts.LIR.arm64GenericHelperIds)
            func.LIR.codegenFacts
          |> Option.value ~default:StringOrder.Map.empty
        in
        StringOrder.Map.fold
          (fun label id ids ->
            match StringOrder.Map.find_opt label ids with
            | Some existing when existing <> id ->
                Crash.crash
                  ("ARM64 generic helper '" ^ label
                 ^ "' has conflicting identities")
            | _ -> StringOrder.Map.add label id ids)
          localIds ids)
      StringOrder.Map.empty functions
  in
  let functionNames =
    StringOrder.Map.fold
      (fun name id names -> FunctionIdMap.addName id name names)
      helperIds
      (List.fold_left
         (fun names (func : LIR.functionDef) ->
           FunctionIdMap.addName func.LIR.id func.LIR.name names)
         FunctionIdMap.empty functions)
  in
  {
    target;
    options;
    releaseTypes;
    rawSlotInitRetainTargets = None;
    closureCaptureTypes;
    functionNames;
    functionName = "";
    instructionSite = "";
    stackSize = 0;
    usedCalleeSaved = [];
    usedCalleeSavedF = [];
    heapOverflowLabel = "";
    recordLirOpExpansion = lirOpExpansionRecorder;
  }

(* The generic destroyer lowers a fixed payload layout, including the
   symbolic calls for its fields. The executable still selects the required
   labels and supplies the closure, list and dict helpers they reference. *)
let prepareReleaseHelpers ctx functions =
  let add label (spec : LIR.arm64PlannedGenericDecHelper) helpers =
    if StringOrder.Map.mem label helpers then helpers
    else
      let code = generatePlannedGenericRefCountDecHelper label spec ctx in
      let helper =
        { size = spec.LIR.payloadSize; plan = spec.LIR.releasePlan; code }
      in
      StringOrder.Map.add label helper helpers
  in
  List.fold_left
    (fun helpers (func : LIR.functionDef) ->
      match func.LIR.codegenFacts with
      | Some { LIR.arm64RcHelperRequirements = Some requirements; _ } ->
          StringOrder.Map.fold add requirements.LIR.plannedGenericDecHelpers
            helpers
      | _ -> helpers)
    StringOrder.Map.empty functions

(* Target and code generation flags are checked when selecting the library.
   Check the actual layout as well, even when the labels are identical. *)
let releaseInstructions shared ctx label
    (spec : LIR.arm64PlannedGenericDecHelper) =
  match
    Option.bind shared (fun library ->
        StringOrder.Map.find_opt label library.releaseHelpers)
  with
  | Some helper
    when helper.size = spec.LIR.payloadSize
         && helper.plan = spec.LIR.releasePlan ->
      helper.code
  | _ -> generatePlannedGenericRefCountDecHelper label spec ctx

(* Finalize save/restore before translating bodies with known retain targets. *)
let prepareLibrary target options releaseTypes graph writes functions work =
  let work =
    Option.map (fun t -> CompilationWork.start t CompilationWork.NativeLibrary) work
  in
  let ctx =
    functionContext target options releaseTypes StringOrder.Map.empty None
      functions
  in
  let trap = preparedHeapOverflowTrapBody target in
  let prepared = ARM64CalleeClobbers.prepare writes functions in
  let add objects final =
    let source = ARM64CalleeClobbers.body final in
    match
      (source.LIR.codegenFacts, FunctionIdMap.tryFind source.LIR.id graph)
    with
    | Some { LIR.arm64RawSlotInitRetainTargets = Some _; _ }, Some references
      when source.LIR.name <> "_start" -> (
        let symbols =
          SpecializationIdentity.FunctionSet.elements references
          |> List.filter_map (fun id ->
              Option.map
                (fun name -> (id, name))
                (FunctionIdMap.tryFind id ctx.functionNames))
        in
        if
          List.length symbols
          <> SpecializationIdentity.FunctionSet.cardinal references
        then objects
        else
          match convertFunction trap ctx source with
          | Error _ -> objects
          | Ok code ->
              let instructions = peepholeOptimize code in
              let template = ARM64_Encoding.prepareSymbolicChunk instructions in
              Option.iter
                (fun report ->
                  CompilationWork.native CompilationWork.LibraryBody report
                    options source)
                work;
              FunctionIdMap.add source.LIR.id
                { final; symbols; instructions; template }
                objects)
    | _ -> objects
  in
  {
    architecture = target;
    flags = options;
    objects = List.fold_left add FunctionIdMap.empty prepared;
    releaseHelpers = prepareReleaseHelpers ctx functions;
  }

let generatePrepared shared work target options preparedReleaseTypes profile
    phaseRecorder (LIR.Program (functions, variantRegistry, recordRegistry)) =
  let lirOpExpansionRecorder = Option.map CodegenProfile.recordOp profile in
  let startPhase () =
    Option.map
      (fun _ -> Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6)
      phaseRecorder
  in
  let recordPhase name timer =
    match (phaseRecorder, timer) with
    | Some record, Some started ->
        record name
          ((Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. started)
    | _ -> ()
  in
  let metadataTimer = startPhase () in
  let registrySetupTimer = startPhase () in
  let heapOverflowTrapBody = preparedHeapOverflowTrapBody target in
  let releaseTypes =
    match preparedReleaseTypes with
    | Some types -> types
    | None ->
        MemoryPlanning.prepareReleaseTypes recordRegistry
          (rcSumShapeRegistryFromVariantRegistry variantRegistry)
  in
  recordPhase "ARM64 Metadata Registry Setup" registrySetupTimer;
  let functionInventoryTimer = startPhase () in
  let sortedFunctions =
    match
      List.partition
        (fun (f : LIR.functionDef) -> f.LIR.name = "_start")
        functions
    with
    | startFunc :: _, otherFuncs -> startFunc :: otherFuncs
    | [], _ -> functions
  in
  recordPhase "ARM64 Metadata Function Inventory" functionInventoryTimer;
  let unionLabelSets sets =
    List.fold_left StringOrder.Set.union StringOrder.Set.empty sets
  in
  let listDecHelperDictDependencyLabels helperLabel =
    if helperLabel = listRefCountDecDictListHelperLabel then
      StringOrder.Set.singleton dictRefCountDecListValueHelperLabel
    else StringOrder.Set.empty
  in
  let summarizeReleasePlan = summarizePrecomputedReleasePlan in
  let emptyRcHelperRequirements = precomputedEmptyRcHelperRequirements in
  let emptyProgramMetadata =
    {
      facts =
        {
          closureCaptureTypes = StringOrder.Map.empty;
          recursiveReleaseTypes = MemoryPlanning.SemanticTypeSet.empty;
          cliArgvHelperLabels = StringOrder.Set.empty;
          needsCliProcessLifecycleHelpers = false;
          needsRuntimeErrorHelper = false;
        };
      rcHelperRequirements = emptyRcHelperRequirements;
    }
  in
  let hasRcHelperRequirements (requirements : rcHelperRequirements) =
    (not (StringOrder.Set.is_empty requirements.LIR.listDecHelperLabels))
    || (not (StringOrder.Map.is_empty requirements.LIR.plannedListDecHelpers))
    || (not
          (StringOrder.Map.is_empty requirements.LIR.plannedGenericDecHelpers))
    || (not (StringOrder.Map.is_empty requirements.LIR.plannedDictDecHelpers))
    || (not (StringOrder.Set.is_empty requirements.LIR.dictDecHelperLabels))
    || requirements.LIR.needsListRcIncHelper
    || requirements.LIR.needsDictRcIncHelper
    || requirements.LIR.needsClosureRcIncHelper
    || requirements.LIR.needsClosureRcDecHelper
    || requirements.LIR.needsStreamRcDecHelper
  in
  let contributesProgramMetadata (func : LIR.functionDef) =
    let facts =
      match func.LIR.codegenFacts with
      | Some facts -> facts
      | None ->
          Crash.crash
            "ARM64 codegen invariant: missing validated function facts"
    in
    let contributesRcHelpers =
      match facts.LIR.arm64RcHelperRequirements with
      | Some requirements -> hasRcHelperRequirements requirements
      | None ->
          Crash.crash
            "ARM64 codegen invariant: missing validated RC helper requirements"
    in
    Option.is_some facts.LIR.closureCaptureTypes
    || (not
          (MemoryPlanning.SemanticTypeSet.is_empty
             facts.LIR.recursiveReleaseTypes))
    || (not
          (MemoryPlanning.SemanticTypeSet.is_empty facts.LIR.rawSlotInitTypes))
    || facts.LIR.needsCliArgvHelper || facts.LIR.needsCliProcessLifecycleHelpers
    || facts.LIR.needsRuntimeErrorHelper || contributesRcHelpers
  in
  let addReleasePlanRequirements = addPrecomputedReleasePlanRequirements in
  let collectRawSlotInitRequirement (requirements : rcHelperRequirements) =
    function
    | Some LIR.SlotInitListRootRetain ->
        { requirements with LIR.needsListRcIncHelper = true }
    | Some LIR.SlotInitDictRootRetain ->
        { requirements with LIR.needsDictRcIncHelper = true }
    | Some LIR.SlotInitClosureRootRetain ->
        { requirements with LIR.needsClosureRcIncHelper = true }
    | Some LIR.SlotInitDynamicBufferRetain
    | Some (LIR.SlotInitGenericRootRetain _)
    | None ->
        requirements
  in
  let collectFunctionMetadata metadata
      ((func : LIR.functionDef), (facts : LIR.functionCodegenFacts)) =
    let withClosureCaptures =
      match facts.LIR.closureCaptureTypes with
      | Some captures ->
          {
            metadata with
            facts =
              {
                metadata.facts with
                closureCaptureTypes =
                  StringOrder.Map.add func.LIR.name captures
                    metadata.facts.closureCaptureTypes;
              };
          }
      | None -> metadata
    in
    let requirements =
      match facts.LIR.arm64RcHelperRequirements with
      | Some planned ->
          mergePrecomputedRcHelperRequirements
            withClosureCaptures.rcHelperRequirements planned
      | None ->
          Crash.crash
            "ARM64 codegen invariant: missing validated RC helper requirements"
    in
    let requirements =
      match facts.LIR.arm64RawSlotInitRetainTargets with
      | Some targets ->
          LIR.SemanticTypeMap.to_seq targets
          |> Seq.map snd
          |> Seq.fold_left collectRawSlotInitRequirement requirements
      | None ->
          MemoryPlanning.SemanticTypeSet.fold
            (fun valueType current ->
              collectRawSlotInitRequirement current
                (slotInitRootRetainTarget releaseTypes valueType))
            facts.LIR.rawSlotInitTypes requirements
    in
    {
      facts =
        {
          withClosureCaptures.facts with
          recursiveReleaseTypes =
            MemoryPlanning.SemanticTypeSet.union
              withClosureCaptures.facts.recursiveReleaseTypes
              facts.LIR.recursiveReleaseTypes;
          cliArgvHelperLabels =
            (if facts.LIR.needsCliArgvHelper then
               StringOrder.Set.add
                 ("__dark_cli_argv_" ^ func.LIR.name)
                 withClosureCaptures.facts.cliArgvHelperLabels
             else withClosureCaptures.facts.cliArgvHelperLabels);
          needsCliProcessLifecycleHelpers =
            withClosureCaptures.facts.needsCliProcessLifecycleHelpers
            || facts.LIR.needsCliProcessLifecycleHelpers;
          needsRuntimeErrorHelper =
            withClosureCaptures.facts.needsRuntimeErrorHelper
            || facts.LIR.needsRuntimeErrorHelper;
        };
      rcHelperRequirements = requirements;
    }
  in
  let finishMetadata instructionMetadata =
    let addPlanRequirements requirements releasePlan =
      let summary = summarizeReleasePlan true releasePlan in
      let withPlanRequirements =
        addReleasePlanRequirements summary requirements
      in
      {
        withPlanRequirements with
        LIR.listDecHelperLabels =
          StringOrder.Set.union withPlanRequirements.LIR.listDecHelperLabels
            summary.LIR.listDecHelperLabels;
        dictDecHelperLabels =
          StringOrder.Set.union withPlanRequirements.LIR.dictDecHelperLabels
            summary.LIR.dictDecHelperLabels;
      }
    in
    let addTypeRequirements requirements typ =
      match tryRcReleasePlanOfType releaseTypes typ with
      | None -> requirements
      | Some releasePlan -> addPlanRequirements requirements releasePlan
    in
    let rcHelperRequirements =
      StringOrder.Map.fold
        (fun _ captureTypes requirements ->
          List.fold_left addTypeRequirements requirements captureTypes)
        instructionMetadata.facts.closureCaptureTypes
        instructionMetadata.rcHelperRequirements
    in
    (* A recursive nominal dec helper calls the helpers of the recursive types
       its fields hold, so those need helpers too. *)
    let rec referencedRecursiveTypes found = function
      | MemoryModel.RecursiveRelease typ ->
          MemoryPlanning.SemanticTypeSet.add typ found
      | MemoryModel.RootRelease (_, _, payload) -> (
          let fields found fieldReleases =
            List.fold_left
              (fun found (MemoryModel.FieldRelease (_, plan)) ->
                referencedRecursiveTypes found plan)
              found fieldReleases
          in
          match payload with
          | MemoryModel.FixedBlockPayloadRelease (_, fieldReleases)
          | MemoryModel.ClosurePayloadRelease fieldReleases ->
              fields found fieldReleases
          | MemoryModel.BoxedSumPayloadRelease (_, fieldReleases, variants) ->
              List.fold_left
                (fun found (variant : MemoryModel.rcBoxedSumVariantRelease) ->
                  fields found variant.MemoryModel.fieldReleases)
                (fields found fieldReleases)
                variants
          | MemoryModel.TaggedListPayloadRelease element ->
              referencedRecursiveTypes found element
          | MemoryModel.DictPayloadRelease (key, value) ->
              referencedRecursiveTypes
                (referencedRecursiveTypes found key)
                value
          | MemoryModel.NoPayloadRelease -> found)
      | MemoryModel.NoReleasePlan | MemoryModel.DynamicBufferRelease _ -> found
    in
    let rec closeRecursiveTypes types =
      let closed =
        MemoryPlanning.SemanticTypeSet.fold
          (fun typ found ->
            referencedRecursiveTypes found
              (MemoryPlanning.releasePlan releaseTypes typ))
          types types
      in
      if MemoryPlanning.SemanticTypeSet.equal closed types then types
      else closeRecursiveTypes closed
    in
    let recursiveReleaseTypes =
      closeRecursiveTypes instructionMetadata.facts.recursiveReleaseTypes
    in
    let instructionMetadata =
      {
        instructionMetadata with
        facts = { instructionMetadata.facts with recursiveReleaseTypes };
      }
    in
    (* Recursive nominal dec helpers release every field of every variant
       themselves, calling the list and dict helpers for those fields. *)
    let rcHelperRequirements =
      MemoryPlanning.SemanticTypeSet.fold
        (fun typ requirements ->
          match MemoryPlanning.releasePlan releaseTypes typ with
          | MemoryModel.RootRelease
              (_, _, MemoryModel.BoxedSumPayloadRelease (_, fields, variants))
            ->
              fields
              @ List.concat_map
                  (fun (variant : MemoryModel.rcBoxedSumVariantRelease) ->
                    variant.MemoryModel.fieldReleases)
                  variants
              |> List.fold_left
                   (fun requirements (MemoryModel.FieldRelease (_, plan)) ->
                     addPlanRequirements requirements plan)
                   requirements
          | MemoryModel.RootRelease
              (_, _, MemoryModel.FixedBlockPayloadRelease (_, fields)) ->
              List.fold_left
                (fun requirements (MemoryModel.FieldRelease (_, plan)) ->
                  addPlanRequirements requirements plan)
                requirements fields
          | plan -> addPlanRequirements requirements plan)
        instructionMetadata.facts.recursiveReleaseTypes rcHelperRequirements
    in
    { instructionMetadata with rcHelperRequirements }
  in
  let summarizeGroup group =
    let summaryTimer = startPhase () in
    let withFacts =
      List.map
        (fun (func : LIR.functionDef) ->
          let facts =
            match func.LIR.codegenFacts with
            | Some facts -> facts
            | None ->
                Crash.crash
                  "ARM64 codegen invariant: missing validated function facts"
          in
          (func, facts))
        group
    in
    let summary =
      List.fold_left collectFunctionMetadata emptyProgramMetadata withFacts
      |> finishMetadata
    in
    recordPhase "ARM64 Metadata Group Summarization" summaryTimer;
    summary
  in
  let programMetadata =
    List.filter contributesProgramMetadata functions |> summarizeGroup
  in
  let rcHelperRequirements = programMetadata.rcHelperRequirements in
  let needsCliProcessLifecycleHelpers =
    programMetadata.facts.needsCliProcessLifecycleHelpers
  in
  let plannedListDecHelpers = rcHelperRequirements.LIR.plannedListDecHelpers in
  let plannedGenericDecHelpers =
    rcHelperRequirements.LIR.plannedGenericDecHelpers
  in
  let plannedDictDecHelpers = rcHelperRequirements.LIR.plannedDictDecHelpers in
  let ctx =
    functionContext target options releaseTypes
      programMetadata.facts.closureCaptureTypes lirOpExpansionRecorder functions
  in
  let functionNames = ctx.functionNames in
  let recursiveReleaseSummaries =
    MemoryPlanning.SemanticTypeSet.elements
      programMetadata.facts.recursiveReleaseTypes
    |> List.map (fun sourceType ->
        MemoryPlanning.releasePlan releaseTypes sourceType
        |> summarizePrecomputedReleasePlan true)
  in
  let plannedListDecHelpers =
    List.fold_left
      (fun helpers (summary : LIR.arm64ReleasePlanSummary) ->
        StringOrder.Map.fold StringOrder.Map.add
          summary.LIR.plannedListDecHelpers helpers)
      plannedListDecHelpers recursiveReleaseSummaries
  in
  let plannedDictDecHelpers =
    List.fold_left
      (fun helpers (summary : LIR.arm64ReleasePlanSummary) ->
        StringOrder.Map.fold StringOrder.Map.add
          summary.LIR.plannedDictDecHelpers helpers)
      plannedDictDecHelpers recursiveReleaseSummaries
  in
  recordPhase "ARM64 Codegen Metadata" metadataTimer;
  let translate reason (func : LIR.functionDef) =
    let run () =
      Option.iter
        (fun report -> CompilationWork.native reason report options func)
        work;
      convertFunction heapOverflowTrapBody ctx func
      |> Result.map peepholeOptimize
    in
    match profile with
    | None -> run ()
    | Some profile ->
        let started = Mtime_clock.elapsed_ns () in
        let result = run () in
        let elapsed = Int64.sub (Mtime_clock.elapsed_ns ()) started in
        CodegenProfile.recordFunction profile func elapsed
          (Result.fold ~ok:List.length ~error:(fun _ -> 0) result);
        result
  in
  let convert (func : LIR.functionDef) =
    Option.iter
      (fun report -> CompilationWork.nativeLink report options func)
      work;
    (* Two versions with one ID can coexist in one program. Check the
       actual occurrence after refinement, including its symbol bindings. *)
    let local why = Result.map (fun code -> Local code) (translate why func) in
    match shared with
    | None -> local CompilationWork.NoMatchingLibrary
    | Some library -> (
        match FunctionIdMap.tryFind func.LIR.id library.objects with
        | None -> local CompilationWork.MissingBody
        | Some body when ARM64CalleeClobbers.body body.final != func ->
            local CompilationWork.DifferentBody
        | Some body ->
            if List.for_all
                 (fun (id, name) ->
                   FunctionIdMap.tryFind id functionNames = Some name)
                 body.symbols
            then Ok (Library body)
            else local CompilationWork.DifferentSymbols)
  in
  let functionTimer = startPhase () in
  let convertedFunctionChunks = ResultList.mapResults convert sortedFunctions in
  recordPhase "ARM64 Codegen Functions" functionTimer;
  convertedFunctionChunks
  |> Result.map (fun functionChunks ->
      let functionChunks =
        if needsCliProcessLifecycleHelpers then
          List.map
            (function
              | Local chunk
                when List.mem (Symbolic.Label "_epilogue__start") chunk ->
                  Local
                    (List.concat_map
                       (fun instruction ->
                         if instruction = Symbolic.Label "_epilogue__start" then
                           [
                             instruction;
                             Symbolic.BL "__dark_cli_cleanup_processes";
                           ]
                         else [ instruction ])
                       chunk)
              | chunk -> chunk)
            functionChunks
        else functionChunks
      in
      let helperTimer = startPhase () in
      let needsBlockRoutines =
        List.exists
          (fun chunk -> List.exists callsBlockRoutine (instructions chunk))
          functionChunks
      in
      let generateHelperInstructions () =
        let helperMetadataTimer = startPhase () in
        (* Shared collection bodies use the dependencies of ordinary generic
           releases. Dict helpers can introduce list dependencies. Plan those
           before selecting the list helpers whose elements need outlining. *)
        let addCollectionHelper size plan helpers =
          match collectionGenericDecHelper size plan with
          | None -> helpers
          | Some label -> (
              match StringOrder.Map.find_opt label helpers with
              | Some (existingSize, existingPlan, _)
                when existingSize <> size || existingPlan <> plan ->
                  Crash.crash
                    ("planned collection RC helper label collision for " ^ label)
              | Some _ -> helpers
              | None ->
                  let summary = summarizeReleasePlan false plan in
                  StringOrder.Map.add label (size, plan, summary) helpers)
        in
        let dictCollectionHelpers =
          StringOrder.Map.fold
            (fun _ plan helpers ->
              match plan with
              | MemoryModel.RootRelease
                  ( _,
                    MemoryModel.DictHeap,
                    MemoryModel.DictPayloadRelease
                      ( _,
                        (MemoryModel.RootRelease
                           (size, MemoryModel.GenericHeap, _) as value) ) ) ->
                  addCollectionHelper size value helpers
              | _ -> helpers)
            plannedDictDecHelpers StringOrder.Map.empty
        in
        let collectionSummaries helpers =
          StringOrder.Map.bindings helpers
          |> List.map (fun (_, (_, _, summary)) -> summary)
        in
        let dictCollectionSummaries =
          collectionSummaries dictCollectionHelpers
        in
        let dictCollectionListLabels =
          List.map
            (fun (summary : rcReleasePlanSummary) ->
              summary.LIR.listDecHelperLabels)
            dictCollectionSummaries
          |> unionLabelSets
        in
        let listDecHelperDependencyLabels helperLabel =
          match StringOrder.Map.find_opt helperLabel plannedListDecHelpers with
          | Some (_, releasePlan) ->
              StringOrder.Set.remove helperLabel
                (summarizeReleasePlan false releasePlan).LIR.listDecHelperLabels
          | None -> StringOrder.Set.empty
        in
        let rec expandListDecHelperDependencies selectedLabels = function
          | [] -> selectedLabels
          | helperLabel :: rest ->
              let dependencies =
                listDecHelperDependencyLabels helperLabel
                |> StringOrder.Set.filter (fun dependencyLabel ->
                    not (StringOrder.Set.mem dependencyLabel selectedLabels))
              in
              expandListDecHelperDependencies
                (StringOrder.Set.union selectedLabels dependencies)
                (rest @ StringOrder.Set.elements dependencies)
        in
        let neededListRcDecHelperLabels =
          let calledLabels =
            StringOrder.Set.union rcHelperRequirements.LIR.listDecHelperLabels
              dictCollectionListLabels
          in
          if StringOrder.Set.is_empty calledLabels then StringOrder.Set.empty
          else
            let rootLabels =
              StringOrder.Set.add listRefCountDecHelperLabel calledLabels
            in
            expandListDecHelperDependencies rootLabels
              (StringOrder.Set.elements rootLabels)
        in
        let collectionHelpers =
          StringOrder.Set.fold
            (fun label helpers ->
              match StringOrder.Map.find_opt label plannedListDecHelpers with
              | Some (size, plan) -> addCollectionHelper size plan helpers
              | None -> helpers)
            neededListRcDecHelperLabels dictCollectionHelpers
        in
        let collectionSummaries = collectionSummaries collectionHelpers in
        let collectionDictLabels =
          List.map
            (fun (summary : rcReleasePlanSummary) ->
              summary.LIR.dictDecHelperLabels)
            collectionSummaries
          |> unionLabelSets
        in
        let selectedPlannedListHelpersNeed predicate selectedLabels =
          StringOrder.Map.bindings plannedListDecHelpers
          |> List.exists (fun (helperLabel, (_, plan)) ->
              StringOrder.Set.mem helperLabel selectedLabels
              && MemoryModel.releasePlanContains predicate plan)
        in
        let selectedStaticListHelpersNeed directSpecNeed selectedLabels =
          List.exists
            (fun (spec : listRefCountDecHelperSpec) ->
              StringOrder.Set.mem spec.label selectedLabels
              && directSpecNeed spec)
            listRefCountDecHelperSpecs
        in
        let dictDecHelperDependencyLabels helperLabel =
          match StringOrder.Map.find_opt helperLabel plannedDictDecHelpers with
          | Some
              (MemoryModel.RootRelease
                 ( _,
                   MemoryModel.DictHeap,
                   MemoryModel.DictPayloadRelease (_, valueRelease) )) -> (
              match valueRelease with
              | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
                  StringOrder.Set.singleton dictRefCountDecListValueHelperLabel
              | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
                  StringOrder.Set.singleton
                    (dictDecHelperForReleasePlan valueRelease)
              | MemoryModel.RootRelease (_, MemoryModel.GenericHeap, _) ->
                  let lists =
                    (summarizeReleasePlan false valueRelease)
                      .LIR.listDecHelperLabels
                  in
                  let dicts =
                    (summarizeReleasePlan true valueRelease)
                      .LIR.dictDecHelperLabels
                  in
                  StringOrder.Set.union lists dicts
              | _ -> StringOrder.Set.empty)
          | Some other ->
              Crash.crash
                ("ARM64 planned dict dependency labels require a DictHeap \
                  release plan, got "
                ^ StructuralFormat.format (releasePlanDescription other))
          | None ->
              if helperLabel = dictRefCountDecListValueHelperLabel then
                StringOrder.Set.singleton listRefCountDecHelperLabel
              else if helperLabel = dictRefCountDecDictValueHelperLabel then
                StringOrder.Set.singleton dictRefCountDecHelperLabel
              else if helperLabel = dictRefCountDecDictListValueHelperLabel then
                StringOrder.Set.singleton dictRefCountDecListValueHelperLabel
              else if
                helperLabel = dictRefCountDecTupleStringListValueHelperLabel
              then StringOrder.Set.singleton listRefCountDecHelperLabel
              else if
                helperLabel = dictRefCountDecTupleStringListDictValueHelperLabel
              then
                StringOrder.Set.of_list
                  [ listRefCountDecHelperLabel; dictRefCountDecHelperLabel ]
              else StringOrder.Set.empty
        in
        let neededDictRcDecHelperLabels =
          let listHelperDictLabels =
            StringOrder.Set.elements neededListRcDecHelperLabels
            |> List.map (fun helperLabel ->
                let staticLabels =
                  listDecHelperDictDependencyLabels helperLabel
                in
                let plannedLabels =
                  StringOrder.Map.find_opt helperLabel plannedListDecHelpers
                  |> Option.map (fun (_, plan) ->
                      (summarizeReleasePlan false plan).LIR.dictDecHelperLabels)
                  |> Option.value ~default:StringOrder.Set.empty
                in
                StringOrder.Set.union staticLabels plannedLabels)
            |> unionLabelSets
          in
          let directLabels =
            StringOrder.Set.union listHelperDictLabels
              (StringOrder.Set.union
                 rcHelperRequirements.LIR.dictDecHelperLabels
                 collectionDictLabels)
          in
          let rec expandDependencies selectedLabels = function
            | [] -> selectedLabels
            | helperLabel :: rest ->
                let dependencies =
                  dictDecHelperDependencyLabels helperLabel
                  |> StringOrder.Set.filter (fun dependency ->
                      not (StringOrder.Set.mem dependency selectedLabels))
                in
                expandDependencies
                  (StringOrder.Set.union selectedLabels dependencies)
                  (rest @ StringOrder.Set.elements dependencies)
          in
          expandDependencies directLabels
            (StringOrder.Set.elements directLabels)
        in
        let listRcDecHelperLabelsFromDictHelpers =
          StringOrder.Set.elements neededDictRcDecHelperLabels
          |> List.map dictDecHelperDependencyLabels
          |> unionLabelSets
          |> StringOrder.Set.filter (fun label ->
              label = listRefCountDecHelperLabel)
        in
        let selectedListRcDecHelperLabels =
          StringOrder.Set.union neededListRcDecHelperLabels
            listRcDecHelperLabelsFromDictHelpers
        in
        let needsDictRcDecHelper =
          StringOrder.Set.mem dictRefCountDecHelperLabel
            neededDictRcDecHelperLabels
        in
        let needsDictRcDecListValueHelper =
          StringOrder.Set.mem dictRefCountDecListValueHelperLabel
            neededDictRcDecHelperLabels
        in
        let needsDictRcDecDictValueHelper =
          StringOrder.Set.mem dictRefCountDecDictValueHelperLabel
            neededDictRcDecHelperLabels
        in
        let needsDictRcDecDictListValueHelper =
          StringOrder.Set.mem dictRefCountDecDictListValueHelperLabel
            neededDictRcDecHelperLabels
        in
        let needsDictRcDecTupleStringListValueHelper =
          StringOrder.Set.mem dictRefCountDecTupleStringListValueHelperLabel
            neededDictRcDecHelperLabels
        in
        let needsDictRcDecTupleStringListDictValueHelper =
          StringOrder.Set.mem dictRefCountDecTupleStringListDictValueHelperLabel
            neededDictRcDecHelperLabels
        in
        let needsDictRcDecSumStringValueHelper =
          StringOrder.Set.mem dictRefCountDecSumStringValueHelperLabel
            neededDictRcDecHelperLabels
        in
        recordPhase "ARM64 Metadata Helper Planning" helperMetadataTimer;
        let helperSelectionTimer = startPhase () in
        let containsRoot kind = function
          | MemoryModel.RootRelease (_, actual, _) -> kind = actual
          | _ -> false
        in
        let selectedListHelpersNeedDictDecHelper =
          selectedStaticListHelpersNeed
            (fun spec -> spec.releaseLeafDictPayload)
            selectedListRcDecHelperLabels
          || selectedPlannedListHelpersNeed
               (containsRoot MemoryModel.DictHeap)
               selectedListRcDecHelperLabels
        in
        let selectedListHelpersNeedClosureDecHelper =
          selectedStaticListHelpersNeed
            (fun spec -> spec.releaseLeafClosurePayload)
            selectedListRcDecHelperLabels
          || selectedPlannedListHelpersNeed
               (containsRoot MemoryModel.ClosureHeap)
               selectedListRcDecHelperLabels
        in
        let plannedDictHelpersNeedClosureDecHelper =
          StringOrder.Map.exists
            (fun _ plan ->
              MemoryModel.releasePlanContains
                (containsRoot MemoryModel.ClosureHeap)
                plan)
            plannedDictDecHelpers
        in
        let selectedListHelpersNeedStreamDecHelper =
          selectedPlannedListHelpersNeed
            (containsRoot MemoryModel.StreamHeap)
            selectedListRcDecHelperLabels
        in
        let plannedDictHelpersNeedStreamDecHelper =
          StringOrder.Map.exists
            (fun _ plan ->
              MemoryModel.releasePlanContains
                (containsRoot MemoryModel.StreamHeap)
                plan)
            plannedDictDecHelpers
        in
        let needsClosureRcDecHelper =
          rcHelperRequirements.LIR.needsClosureRcDecHelper
        in
        let collectionHelpersNeedClosureDecHelper =
          List.exists
            (fun (summary : rcReleasePlanSummary) ->
              summary.LIR.needsClosureRcDecHelper)
            collectionSummaries
        in
        let selectedClosureHelpersNeedStreamDecHelper =
          if
            needsClosureRcDecHelper || selectedListHelpersNeedClosureDecHelper
            || plannedDictHelpersNeedClosureDecHelper
            || collectionHelpersNeedClosureDecHelper
          then
            StringOrder.Map.exists
              (fun _ captureTypes ->
                List.exists
                  (fun captureType ->
                    tryRcReleasePlanOfType releaseTypes captureType
                    |> Option.fold ~none:false
                         ~some:
                           (MemoryModel.releasePlanContains
                              (containsRoot MemoryModel.StreamHeap)))
                  captureTypes)
              ctx.closureCaptureTypes
          else false
        in
        let needsStreamRcDecHelper =
          rcHelperRequirements.LIR.needsStreamRcDecHelper
          || List.exists
               (fun (summary : rcReleasePlanSummary) ->
                 summary.LIR.needsStreamRcDecHelper)
               collectionSummaries
          || selectedListHelpersNeedStreamDecHelper
          || plannedDictHelpersNeedStreamDecHelper
          || selectedClosureHelpersNeedStreamDecHelper
        in
        let emitClosureRcDecHelper =
          needsClosureRcDecHelper || selectedListHelpersNeedClosureDecHelper
          || plannedDictHelpersNeedClosureDecHelper
          || collectionHelpersNeedClosureDecHelper || needsStreamRcDecHelper
        in
        recordPhase "ARM64 Helper Selection" helperSelectionTimer;
        let listHelperTimer = startPhase () in
        let listRcHelpers =
          (if rcHelperRequirements.LIR.needsListRcIncHelper then
             generateListRefCountIncHelper ()
           else [])
          @ generateNeededListRefCountDecHelpers ctx
              selectedListRcDecHelperLabels plannedListDecHelpers
        in
        recordPhase "ARM64 Helper List Generation" listHelperTimer;
        let genericHelperTimer = startPhase () in
        let genericRcHelpers =
          StringOrder.Map.bindings plannedGenericDecHelpers
          |> List.concat_map (fun (helperLabel, spec) ->
              releaseInstructions shared ctx helperLabel spec)
        in
        let genericRcHelpers =
          genericRcHelpers
          @ (StringOrder.Map.bindings collectionHelpers
            |> List.concat_map (fun (label, (size, plan, _)) ->
                match
                  StringOrder.Map.find_opt label plannedGenericDecHelpers
                with
                | Some spec
                  when spec.LIR.payloadSize <> size
                       || spec.LIR.releasePlan <> plan ->
                    Crash.crash
                      ("planned generic RC helper label collision for " ^ label)
                | Some _ -> []
                | None -> generateGenericDestroyHelper label size plan ctx))
        in
        recordPhase "ARM64 Helper Generic Release Generation" genericHelperTimer;
        let dictHelperTimer = startPhase () in
        let dictRcHelpers =
          (if rcHelperRequirements.LIR.needsDictRcIncHelper then
             generateDictRefCountIncHelper ()
           else [])
          @ (StringOrder.Map.bindings plannedDictDecHelpers
            |> List.concat_map (fun (helperLabel, releasePlan) ->
                generatePlannedDictRefCountDecHelper helperLabel releasePlan ctx)
            )
          @ (if
               needsDictRcDecHelper || selectedListHelpersNeedDictDecHelper
               || not (StringOrder.Map.is_empty plannedDictDecHelpers)
             then
               generateDictRefCountDecHelper dictRefCountDecHelperLabel
                 MemoryModel.NoReleasePlan false false None false false None
                 false false false ctx
             else [])
          @ (if needsDictRcDecListValueHelper then
               generateDictRefCountDecHelper dictRefCountDecListValueHelperLabel
                 MemoryModel.NoReleasePlan false true None false false None
                 false false false ctx
             else [])
          @ (if needsDictRcDecDictValueHelper then
               generateDictRefCountDecHelper dictRefCountDecDictValueHelperLabel
                 MemoryModel.NoReleasePlan false false
                 (Some dictRefCountDecHelperLabel) false false None false false
                 false ctx
             else [])
          @ (if needsDictRcDecDictListValueHelper then
               generateDictRefCountDecHelper
                 dictRefCountDecDictListValueHelperLabel
                 MemoryModel.NoReleasePlan false false
                 (Some dictRefCountDecListValueHelperLabel) false false None
                 false false false ctx
             else [])
          @ (if needsDictRcDecTupleStringListValueHelper then
               generateDictRefCountDecHelper
                 dictRefCountDecTupleStringListValueHelperLabel
                 MemoryModel.NoReleasePlan false false None false false None
                 true false false ctx
             else [])
          @ (if needsDictRcDecTupleStringListDictValueHelper then
               generateDictRefCountDecHelper
                 dictRefCountDecTupleStringListDictValueHelperLabel
                 MemoryModel.NoReleasePlan false false None false false None
                 false true false ctx
             else [])
          @
          if needsDictRcDecSumStringValueHelper then
            generateDictRefCountDecHelper
              dictRefCountDecSumStringValueHelperLabel MemoryModel.NoReleasePlan
              false false None false false None false false true ctx
          else []
        in
        recordPhase "ARM64 Helper Dict Generation" dictHelperTimer;
        let closureHelperTimer = startPhase () in
        let closureRcHelpers =
          (if rcHelperRequirements.LIR.needsClosureRcIncHelper then
             generateClosureRefCountIncHelper ()
           else [])
          @
          if emitClosureRcDecHelper then
            generateClosureRefCountDecHelper listDecHelperForReleasePlan
              dictDecHelperForReleasePlan ctx
          else []
        in
        let streamRcHelpers =
          if needsStreamRcDecHelper then generateStreamRefCountDecHelper ctx
          else []
        in
        recordPhase "ARM64 Helper Closure Stream Generation" closureHelperTimer;
        let recursiveHelperTimer = startPhase () in
        let recursiveNominalRcHelpers =
          MemoryPlanning.SemanticTypeSet.elements
            programMetadata.facts.recursiveReleaseTypes
          |> List.concat_map
               (generateRecursiveNominalRefCountDecHelper
                  listDecHelperForReleasePlan dictDecHelperForReleasePlan ctx)
        in
        recordPhase "ARM64 Helper Recursive Nominal Generation"
          recursiveHelperTimer;
        let cliHelperTimer = startPhase () in
        let cliArgvHelpers =
          StringOrder.Set.elements programMetadata.facts.cliArgvHelperLabels
          |> List.concat_map (generateCliArgvHelper ctx)
        in
        let cliHelpers =
          cliArgvHelpers
          @ (if needsCliProcessLifecycleHelpers then
               generateChildLaunchHelper target
             else [])
          @
          if needsCliProcessLifecycleHelpers then generateChildCleanupHelper ctx
          else []
        in
        recordPhase "ARM64 Helper CLI Generation" cliHelperTimer;
        let helpers =
          listRcHelpers @ genericRcHelpers @ dictRcHelpers @ closureRcHelpers
          @ streamRcHelpers @ recursiveNominalRcHelpers @ cliHelpers
        in
        let needsBlockRoutines =
          needsBlockRoutines || List.exists callsBlockRoutine helpers
        in
        let helperInstructions =
          helpers
          @ (if needsBlockRoutines then generateBlockRoutines target else [])
          @
          match options.profileDirectory with
          | None ->
              if
                programMetadata.facts.needsRuntimeErrorHelper
                || needsBlockRoutines
              then generateRuntimeErrorHelper target
              else []
          | Some directory ->
              generateRuntimeErrorHelper ~first:ARM64Profile.finishHook target
              @ ARM64Profile.genRuntime ~directory ~commit:BuildInfo.hash
                  (StringOrder.Map.bindings options.profileIds
                  |> List.sort (fun (_, a) (_, b) -> compare a b)
                  |> List.map (fun (name, _) ->
                      { ProfiledFns.name; kind = ProfiledFns.kindOf name }))
        in
        let peepholeTimer = startPhase () in
        let optimized = peepholeOptimize helperInstructions in
        recordPhase "ARM64 Codegen Peephole" peepholeTimer;
        optimized
      in
      let optimizedHelperInstructions = generateHelperInstructions () in
      recordPhase "ARM64 Codegen Helpers" helperTimer;
      let assemblyTimer = startPhase () in
      let generated =
        {
          chunks = functionChunks @ [ Local optimizedHelperInstructions ];
          functionNames =
            sortedFunctions
            |> List.map (fun (func : LIR.functionDef) -> func.LIR.name)
            |> StringOrder.Set.of_list;
        }
      in
      recordPhase "ARM64 Codegen Assembly" assemblyTimer;
      generated)

let generateWithPlan ?(libraries = []) ?work target options preparedReleaseTypes
    knownCalleeWrites profile phaseRecorder
    (LIR.Program (functions, variants, records)) =
  let shared =
    if Option.is_some profile || Option.is_some options.profileDirectory then
      None
    else
      List.find_opt
        (fun library ->
          library.architecture = target && library.flags = options)
        libraries
  in
  let prepared =
    Option.map (fun library id ->
      Option.map (fun assembled -> assembled.final)
        (FunctionIdMap.tryFind id library.objects)) shared
  in
  let refinedFunctions =
    ARM64CalleeClobbers.refineWithKnown ?prepared knownCalleeWrites functions
  in
  let refinedProgram = LIR.Program (refinedFunctions, variants, records) in
  let missingFacts =
    List.find_map
      (fun (func : LIR.functionDef) ->
        match func.LIR.codegenFacts with
        | None ->
            Some
              ("ARM64 codegen requires prepared LIR; function '" ^ func.LIR.name
             ^ "' has no codegen facts")
        | Some facts when Option.is_none facts.LIR.arm64RcHelperRequirements ->
            Some
              ("ARM64 codegen requires prepared LIR; function '" ^ func.LIR.name
             ^ "' has no ARM64 helper plan")
        | Some _ -> None)
      functions
  in
  match missingFacts with
  | Some error -> Error error
  | None ->
      generatePrepared shared work target options preparedReleaseTypes profile
        phaseRecorder refinedProgram

let generateARM64WithOptions target options program =
  generateWithPlan target options None None None None program

(*
   Convert LIR program to ARM64 instructions (uses default options)
*)
let generateARM64 target program =
  generateARM64WithOptions target defaultOptions program
