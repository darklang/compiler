(* SSAPipeline.ml - Construct and optimize typed SSA for native compilation. *)
[@@@warning "-4"]

open CompilerOptions
open PipelineDiagnostics
module F = SpecializationIdentity.FunctionSet

let ( let* ) = Result.bind
let ( let+ ) value f = Result.map f value

(* The stdlib contains enough mutually connected helpers that the general user
   program policy causes excessive compile-time and ANF growth. This policy is
   deliberately limited to shallow, very small ordinary helpers; the other
   specialized inlining modes remain available to user programs. *)
let stdlibInliningConfig =
  {
    InliningCommon.maxFunctionSize = 1;
    maxInlineDepth = 1;
    maxExternalInlineSites = 0;
    maxBoundedLoopIterations = 0;
    maxBoundedLoopExpansion = 0;
    maxProjectedInlineSize = 0;
    maxProjectedInlineSites = 0;
  }

let buildSSA ?compiledApart ?resultOutput ~summarizeInitial verbosity
    (options : compilerOptions) elapsed (registries : AST_to_SSA.registries)
    inliningConfig externalInlineCandidates
    externalOptimizationFunctions nonInlineableFunctionNames functions
    ownershipContracts specializeInternalSignatures passTimingRecorder =
  let elapsedDetail enabled duration =
    if verbosity >= 2 && enabled then
      let scaled = duration *. 10. in
      let lower = Float.floor scaled in
      let rounded =
        if scaled -. lower = 0.5 then
          if Float.rem lower 2. = 0. then lower else lower +. 1.
        else Float.round scaled
      in
      Output.println ("        " ^ FloatFormat.roundTrip (rounded /. 10.) ^ "ms")
  in
  let anfOptions = buildANFOptimizeOptions options in
  let ssaPassLabel =
    formatPassGroup "SSA Optimizations"
      [
        ("const_folding", anfOptions.ANFConstants.enableConstFolding);
        ("const_prop", anfOptions.ANFConstants.enableConstProp);
        ("copy_prop", anfOptions.ANFConstants.enableCopyProp);
        ("dce", anfOptions.ANFConstants.enableDCE);
        ("cse", anfOptions.ANFConstants.enableCSE);
        ("strength_reduction", anfOptions.ANFConstants.enableStrengthReduction);
      ]
  in
  if shouldDumpIR verbosity options.dumpSSA then (
    Output.println "=== SSA (before optimization) ===";
    Output.println
      (SSAPrinter.formatSSADump registries.AST_to_SSA.functionNames
         options.dumpFunction options.dumpIRSummary functions);
    Output.println "");
  let singletonRecursiveNames =
    List.filter_map
      (fun (func : SSAANF.functionDef) ->
        match
          FunctionIdMap.tryFind func.SSAANF.id
            registries.AST_to_SSA.recursiveMembers
        with
        | Some memberInfo
          when memberInfo.AST.typed.AST.resolved.AST.availability
               = AST.SelfRecursiveMember ->
            Some func.SSAANF.id
        | _ -> None)
      functions
    |> F.of_list
  in
  let anfOptimizeContext =
    {
      ANFConstants.typeReg =
        registries.AST_to_SSA.releaseTypes.MemoryPlanning.recordFields;
      recordTypeParams = registries.AST_to_SSA.recordTypeParamsReg;
      sumShapeReg = registries.AST_to_SSA.releaseTypes.MemoryPlanning.sumShapes;
      functionNames = registries.AST_to_SSA.functionNames;
      functionIds = registries.AST_to_SSA.functionIds;
    }
  in
  let preSpecializationContext =
    AST_to_SSA.typeContext
      {
        registries with
        AST_to_SSA.funcReg =
          SSAANF.extendRegistry functions registries.AST_to_SSA.funcReg;
      }
  in
  let ssaBeforeSpecialization =
    SSAIntrinsics.canonicalize registries.AST_to_SSA.functionIds
      preSpecializationContext.RcTypeFacts.funcReg functions
    |> ConstantData.rewrite registries.AST_to_SSA.functionIds
  in
  let accumulatorStart = elapsed () in
  let initialSSA =
    if anfOptions.ANFConstants.enableTailRecursionModuloOperation then (
      if verbosity >= 1 then
        Output.println "  [ssa.accumulators] SSA Accumulator Lowering...";
      SSAAccumulatorLowering.lower anfOptimizeContext
        singletonRecursiveNames externalOptimizationFunctions
        ssaBeforeSpecialization)
    else ssaBeforeSpecialization
  in
  let duration = elapsed () -. accumulatorStart in
  recordPassTiming passTimingRecorder "SSA Accumulator Lowering" duration;
  elapsedDetail true duration;
  if shouldDumpIR verbosity options.dumpSSA then (
    Output.println "=== SSA (after accumulator lowering) ===";
    Output.println
      (SSAPrinter.formatSSADump registries.AST_to_SSA.functionNames
         options.dumpFunction options.dumpIRSummary initialSSA);
    Output.println "");
  let preSpecializationContext =
    {
      preSpecializationContext with
      RcTypeFacts.funcReg =
        SSAANF.extendRegistry initialSSA
          preSpecializationContext.RcTypeFacts.funcReg;
    }
  in
  let* ssaBeforeSpecialization =
    match resultOutput with
    | None -> Ok initialSSA
    | Some entry ->
        if verbosity >= 1 then
          Output.println "  [ssa.print-result] Print Insertion...";
        let start = elapsed () in
        let+ functions =
          PrintInsertion.insertInEntry registries.AST_to_SSA.functionIds
            registries.AST_to_SSA.functionNames preSpecializationContext
            options.nativeLayoutProbe entry initialSSA
        in
        let duration = elapsed () -. start in
        recordPassTiming passTimingRecorder "Print Insertion" duration;
        elapsedDetail true duration;
        if shouldDumpIR verbosity options.dumpSSA then (
          Output.println "=== SSA (after Print insertion) ===";
          Output.println
            (SSAPrinter.formatSSADump registries.AST_to_SSA.functionNames
               options.dumpFunction options.dumpIRSummary functions);
          Output.println "");
        functions
  in
  let* () =
    RcSSAContractVerification.verify preSpecializationContext ownershipContracts
      ssaBeforeSpecialization
    |> Result.map_error (fun error ->
        "Reference count insertion error: " ^ error)
  in
  let ssaBeforeSpecialization, listBoundsWorkers =
    if options.disableSSAOpt then (ssaBeforeSpecialization, [])
    else
      SSAListBounds.split ~scanReads:specializeInternalSignatures
        registries.AST_to_SSA.functionIds
        registries.AST_to_SSA.functionNames preSpecializationContext.RcTypeFacts.funcReg
        ssaBeforeSpecialization
  in
  let initialSSA = initialSSA @ listBoundsWorkers in
  let ssaBeforeSpecialization = ssaBeforeSpecialization @ listBoundsWorkers in
  let initialSummary = summarizeInitial ssaBeforeSpecialization in
  if verbosity >= 1 then
    Output.println ("  [ssa.optimize] " ^ ssaPassLabel ^ "...");
  let ssaOptStart = elapsed () in
  let runSSAOptimize =
    anfOptions.ANFConstants.enableConstFolding
    || anfOptions.ANFConstants.enableConstProp
    || anfOptions.ANFConstants.enableCopyProp
    || anfOptions.ANFConstants.enableDCE || anfOptions.ANFConstants.enableCSE
    || anfOptions.ANFConstants.enableStrengthReduction
  in
  let ssaBeforeSpecialization =
    if runSSAOptimize then
      SSAOptimization.optimizeFunctions anfOptimizeContext anfOptions
        ssaBeforeSpecialization
    else ssaBeforeSpecialization
  in
  let ssaBeforeSpecialization, cursorWorkers, cursorExclusions =
    if options.disableSSAOpt || options.disableTCO then
      (ssaBeforeSpecialization, [], F.empty)
    else
      SSAListCursors.lower ~includeUserFunctions:specializeInternalSignatures
        registries.AST_to_SSA.functionIds
        registries.AST_to_SSA.functionNames ssaBeforeSpecialization
  in
  let nonInlineableFunctionNames =
    F.union nonInlineableFunctionNames cursorExclusions
  in
  let initialSSA = initialSSA @ cursorWorkers in
  let ssaBeforeSpecialization = ssaBeforeSpecialization @ cursorWorkers in
  let ssaBeforeSpecialization, fallbackWorkers =
    if options.disableSSAOpt then (ssaBeforeSpecialization, [])
    else
      SSAListFallback.specialize preSpecializationContext
        ssaBeforeSpecialization
  in
  let ssaBeforeSpecialization = ssaBeforeSpecialization @ fallbackWorkers in
  recordPassTiming passTimingRecorder "SSA Optimizations"
    (elapsed () -. ssaOptStart);
  let fusionStart = elapsed () in
  let ssaBeforeSpecialization, mapFoldWorkers =
    if options.disableSSAOpt then (ssaBeforeSpecialization, [])
    else
      SSAListMapFold.fuse registries.AST_to_SSA.functionIds
        ssaBeforeSpecialization
  in
  (* Preambles and packages register this inventory before compiling callers.
     Their synthesized closures need to reserve identities across units. *)
  let ssaBeforeSpecialization, bytesFoldWorkers =
    if options.disableSSAOpt then (ssaBeforeSpecialization, [])
    else
      SSABytesFold.fuse registries.AST_to_SSA.functionIds
        preSpecializationContext.RcTypeFacts.funcReg ssaBeforeSpecialization
  in
  let ssaBeforeSpecialization, partitionWorkers =
    if options.disableSSAOpt then (ssaBeforeSpecialization, [])
    else
      SSAListPartition.fuse registries.AST_to_SSA.functionIds
        ssaBeforeSpecialization
  in
  let workers = mapFoldWorkers @ bytesFoldWorkers @ partitionWorkers in
  let initialSSA = initialSSA @ workers in
  let ssaBeforeSpecialization = ssaBeforeSpecialization @ workers in
  recordPassTiming passTimingRecorder "SSA Fusion" (elapsed () -. fusionStart);
  let externals =
    if options.disableInlining || FunctionIdMap.isEmpty externalInlineCandidates
    then FunctionIdMap.empty
    else
      let targets =
        SSACallGraph.referencesFromFunctions ssaBeforeSpecialization
      in
      let rec relevant found = function
        | [] -> found
        | id :: rest when FunctionIdMap.containsKey id found ->
            relevant found rest
        | id :: rest -> (
            match FunctionIdMap.tryFind id externalInlineCandidates with
            | None -> relevant found rest
            | Some template ->
                relevant
                  (FunctionIdMap.add id template found)
                  (F.elements (SSACallGraph.addReferences template F.empty)
                  @ rest))
      in
      relevant FunctionIdMap.empty (F.elements targets)
  in
  if verbosity >= 1 then Output.println "  [ssa.inline] SSA Inlining...";
  let inlineStart = elapsed () in
  let ssaInlined =
    if options.disableInlining then ssaBeforeSpecialization
    else
      SSAInlining.inlineProgramWithExternalCandidatesAndExclusions
        ~inlineTupleLoops:
          (specializeInternalSignatures
          && not (options.disableSSAOpt || options.disableTCO))
        inliningConfig externals nonInlineableFunctionNames initialSSA
        ssaBeforeSpecialization
  in
  let inlineElapsed = elapsed () -. inlineStart in
  recordPassTiming passTimingRecorder "SSA Inlining" inlineElapsed;
  elapsedDetail true inlineElapsed;
  let boundsStart = elapsed () in
  let ssaInlined =
    if options.disableSSAOpt || not specializeInternalSignatures then ssaInlined
    else
      SSAIndexBounds.apply anfOptimizeContext anfOptions
        ~functionRegistry:preSpecializationContext.RcTypeFacts.funcReg
        ~version:(not options.disableTCO) ssaInlined
  in
  recordPassTiming passTimingRecorder "SSA Index Bounds"
    (elapsed () -. boundsStart);
  if verbosity >= 1 && specializeInternalSignatures then
    Output.println
      "  [ssa.specialize-closures] SSA Higher-Order Specialization...";
  let higherOrderStart = elapsed () in
  let higherOrder =
    if options.disableInlining || not specializeInternalSignatures then
      {
        SSAHigherOrderSpecialization.functions = ssaInlined;
        cloneOrigins = FunctionIdMap.empty;
      }
    else
      SSAHigherOrderSpecialization
      .specializeProgramWithExternalFunctionsAndNames
        registries.AST_to_SSA.functionIds
        (List.map snd (FunctionIdMap.toList externals))
        ssaInlined
  in
  let higherOrder =
    if options.disableSSAOpt || FunctionIdMap.isEmpty higherOrder.SSAHigherOrderSpecialization.cloneOrigins then higherOrder
    else
      let functions, cloneOrigins =
        SSAScalarFold.lower registries.AST_to_SSA.functionNames
          higherOrder.SSAHigherOrderSpecialization.cloneOrigins
          higherOrder.SSAHigherOrderSpecialization.functions
      in
      { SSAHigherOrderSpecialization.functions; cloneOrigins }
  in
  (* A clone made for a known lambda calls the lambda's body directly; inline
     it there as any small direct call would have been. *)
  let higherOrder =
    if
      options.disableInlining
      || FunctionIdMap.isEmpty
           higherOrder.SSAHigherOrderSpecialization.cloneOrigins
    then higherOrder
    else
      {
        higherOrder with
        SSAHigherOrderSpecialization.functions =
          SSAInlining.inlineGeneratedInto
            (fun id ->
              FunctionIdMap.containsKey id
                higherOrder.SSAHigherOrderSpecialization.cloneOrigins)
            inliningConfig externals nonInlineableFunctionNames initialSSA
            higherOrder.SSAHigherOrderSpecialization.functions;
      }
  in
  let duration = elapsed () -. higherOrderStart in
  if specializeInternalSignatures then
    recordPassTiming passTimingRecorder "SSA Higher-Order Specialization"
      duration;
  elapsedDetail specializeInternalSignatures duration;
  if verbosity >= 1 && specializeInternalSignatures then
    Output.println "  [ssa.specialize-calls] SSA Direct-Call Specialization...";
  let specializationStart = elapsed () in
  let specialization =
    if options.disableInlining || not specializeInternalSignatures then
      {
        SSADirectCallSpecialization.functions =
          higherOrder.SSAHigherOrderSpecialization.functions;
        cloneOrigins = FunctionIdMap.empty;
      }
    else
      SSADirectCallSpecialization.specializeProgramWithFunctionNames
        ?compiledApart ~functionIds:registries.AST_to_SSA.functionIds
        registries.AST_to_SSA.functionNames
        higherOrder.SSAHigherOrderSpecialization.functions
  in
  let specializationElapsed = elapsed () -. specializationStart in
  if specializeInternalSignatures then
    recordPassTiming passTimingRecorder "SSA Direct-Call Specialization"
      specializationElapsed;
  elapsedDetail specializeInternalSignatures specializationElapsed;
  if verbosity >= 1 && not options.disableSSAOpt then
    Output.println "  [ssa.escape-analysis] SSA Escape Analysis...";
  let escapeStart = elapsed () in
  let escapeCandidates = specialization.SSADirectCallSpecialization.functions in
  let escapeCandidates =
    if
      specializeInternalSignatures
      && not (options.disableTCO || options.disableSSAOpt)
    then
      SSAEscapeAnalysis.splitAggregateLoops registries.AST_to_SSA.typeReg
        registries.AST_to_SSA.releaseTypes.MemoryPlanning.sumShapes
        registries.AST_to_SSA.functionIds
        escapeCandidates
    else escapeCandidates
  in
  let ssaAfterEscape =
    List.map
      (fun ssa ->
        if options.disableSSAOpt then ssa
        else
          SSAEscapeAnalysis.optimizeFunction registries.AST_to_SSA.typeReg
            registries.AST_to_SSA.releaseTypes.MemoryPlanning.sumShapes ssa)
      escapeCandidates
  in
  let escapeElapsed = elapsed () -. escapeStart in
  if not options.disableSSAOpt then
    recordPassTiming passTimingRecorder "SSA Escape Analysis" escapeElapsed;
  elapsedDetail (not options.disableSSAOpt) escapeElapsed;
  let specializedRegistry =
    SSAANF.extendRegistry ssaAfterEscape
      preSpecializationContext.RcTypeFacts.funcReg
  in
  let ctx =
    { preSpecializationContext with RcTypeFacts.funcReg = specializedRegistry }
  in
  if verbosity >= 1 then
    Output.println "  [ssa.reference-counts] Reference Count Insertion...";
  let rcStart = elapsed () in
  (* Specialization has fixed the concrete type arguments. Prepare the shared
     field decisions before planning ownership transfers and inserting RC. *)
  let roots =
    let add = MemoryPlanning.addShapeRoot in
    List.fold_left
      (fun roots (ssa : SSAANF.functionDef) ->
        let roots =
          List.fold_left
            (fun roots (param : ANF.typedParam) -> add roots param.ANF.typ)
            (add roots ssa.SSAANF.returnType)
            ssa.SSAANF.typedParams
        in
        RcTypeFacts.TempMap.fold
          (fun _ typ roots -> add roots typ)
          ssa.SSAANF.freshValueTypes roots)
      MemoryPlanning.SemanticTypeSet.empty ssaAfterEscape
  in
  let shapes = MemoryPlanning.planRecursion ctx.RcTypeFacts.shapes roots in
  let ctx = { ctx with RcTypeFacts.shapes } in
  let loopStates =
    List.map
      (fun ssa ->
        let ordinary, owning =
          if options.disableTCO then
            (RcValueFacts.TempSet.empty, RcValueFacts.TempSet.empty)
          else RcSSARefCountInsertion.loopStateParams ctx ssa
        in
        (ssa, ordinary, owning))
      ssaAfterEscape
  in
  let selfTailCalls target (block : SSAANF.block) =
    match block.SSAANF.terminator with
    | SSAANF.Return (ANF.Var returned) ->
        List.exists
          (fun (id, operation) ->
            match operation with
            | ANF.Call (callee, _) -> callee = target && id = returned
            | _ -> false)
          block.SSAANF.operations
    | _ -> false
  in
  (* An owning entry has a stable identity across separately compiled units.
     Ordinary callers keep using the borrowing entry. *)
  let owningEntries, funcReg =
    List.fold_left
      (fun (entries, registry) ((ssa : SSAANF.functionDef), _, owning) ->
        if RcValueFacts.TempSet.is_empty owning then (entries, registry)
        else
          let id = AST.owningFunctionId ssa.SSAANF.id in
          let name = ssa.SSAANF.name ^ "__owning" in
          let signature =
            AST.TFunction
              ( List.map
                  (fun (param : ANF.typedParam) -> param.ANF.typ)
                  ssa.SSAANF.typedParams,
                ssa.SSAANF.returnType )
          in
          ( FunctionIdMap.add ssa.SSAANF.id { ssa with SSAANF.id; name } entries,
            FunctionIdMap.add id (name, signature) registry ))
      (FunctionIdMap.empty, specializedRegistry)
      loopStates
  in
  let transfers =
    (* Without tail-call lowering, recursive frames retain their own
       arguments through return, including the first record in the chain. *)
    RcSSAConsumingCalls.plan
      ~reuseRecords:(not (options.disableSSAOpt || options.disableTCO))
      ~isListUpdate:RcSSARefCountInsertion.isListUpdate
      { ctx with RcTypeFacts.funcReg } ssaAfterEscape
  in
  let workers =
    List.map (fun (_, _, worker) -> worker) transfers.RcSSAConsumingCalls.workers
  in
  let funcReg = SSAANF.extendRegistry workers funcReg in
  let ctx = { ctx with RcTypeFacts.funcReg } in
  (* Only user units run list pattern specialization after this pass. *)
  let ownListWalks =
    specializeInternalSignatures
    && not (options.disableInlining || options.disableTCO)
  in
  let insert =
    RcSSARefCountInsertion.insertBlockLocal ~ownListWalks
      ~targets:transfers.RcSSAConsumingCalls.targets ctx
  in
  let ssaAfterRC =
    List.concat_map
      (fun ((ssa : SSAANF.functionDef), frontierParams, owningParams) ->
        match FunctionIdMap.tryFind ssa.SSAANF.id owningEntries with
        | None -> [ insert frontierParams RcSSARefCountInsertion.Plain ssa ]
        | Some owning ->
            let borrowing =
              insert frontierParams
                (RcSSARefCountInsertion.RedirectTo
                   ( owning.SSAANF.id,
                     RcSSARefCountInsertion.ownedParams ~ownListWalks ctx
                       owningParams ssa ))
                ssa
            in
            if
              SSAANF.LabelMap.exists
                (fun _ block -> selfTailCalls owning.SSAANF.id block)
                borrowing.SSAANF.blocks
            then
              [
                borrowing;
                insert owningParams
                  (RcSSARefCountInsertion.OwningEntry ssa.SSAANF.id) owning;
              ]
            else [ borrowing ])
      loopStates
    @ List.map
        (fun (original, inputs, worker) ->
          insert inputs (RcSSARefCountInsertion.ConsumingEntry original) worker)
        transfers.RcSSAConsumingCalls.workers
  in
  let contracts = transfers.RcSSAConsumingCalls.contracts in
  let ssaAfterRC =
    if specializeInternalSignatures && not options.disableSSAOpt then
      RcSSABorrowedCalls.specialize ctx contracts ssaAfterEscape ssaAfterRC
    else ssaAfterRC
  in
  let ssaAfterRC, exclusive, contracts =
    if options.disableSSAOpt then (ssaAfterRC, [], contracts)
    else
      RcSSAExclusiveLists.specialize ~audit:options.enableLeakCheck
        ~publish:(not specializeInternalSignatures) funcReg contracts ssaAfterRC
  in
  (* A private record entry is local to this unit. Its stronger input
     contract is only available to callers proved here, after RC insertion. *)
  let ssaAfterRC, records, contracts =
    if
      options.disableSSAOpt || options.disableTCO
      || not specializeInternalSignatures
    then (ssaAfterRC, [], contracts)
    else
      RcSSAExclusiveRecords.specialize ~audit:options.enableLeakCheck contracts
        ssaAfterRC
  in
  let ctx =
    {
      ctx with
      RcTypeFacts.funcReg =
        SSAANF.extendRegistry (exclusive @ records) funcReg;
    }
  in
  let ssaAfterRC = ssaAfterRC @ exclusive @ records in
  let* () = RcSSAContractVerification.verify ctx contracts ssaAfterRC in
  let* () =
    RcSSAContractVerification.verifyAllTransfers
      ~eligibleTransfer:(RcSSAConsumingCalls.eligibleTransfer ctx)
      contracts ssaAfterRC
  in
  let typeMap =
    List.concat_map
      (fun (func : SSAANF.functionDef) ->
        RcTypeFacts.TempMap.bindings func.SSAANF.freshValueTypes)
      ssaAfterRC
    |> List.to_seq |> ANF.TypeMap.ofSeq
  in
  let rcElapsed = elapsed () -. rcStart in
  recordPassTiming passTimingRecorder "Reference Count Insertion" rcElapsed;
  elapsedDetail true rcElapsed;
  (* Separately compiled callers need both the list-returning entry and
     any consuming version selected by ownership inference. *)
  let published = fallbackWorkers @ workers @ exclusive in
  Ok (initialSSA, ssaAfterRC, typeMap, initialSummary, (published, contracts))
