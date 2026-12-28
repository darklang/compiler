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
    maxProjectedTupleInlineSize = 0;
    maxProjectedTupleInlineSites = 0;
  }

let buildSSA ?compiledApart ?resultOutput ~summarizeInitial verbosity
    (options : compilerOptions) elapsed (registries : AST_to_ANF.registries)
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
  if shouldDumpIR verbosity options.dumpANF then (
    Output.println "=== SSA (before optimization) ===";
    Output.println
      (ANFPrinter.formatSSADump registries.AST_to_ANF.functionNames
         options.dumpFunction options.dumpIRSummary functions);
    Output.println "");
  let singletonRecursiveNames =
    List.filter_map
      (fun (func : SSAANF.functionDef) ->
        match
          FunctionIdMap.tryFind func.SSAANF.id
            registries.AST_to_ANF.recursiveMembers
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
      ANFConstants.typeReg = registries.AST_to_ANF.recordFieldsReg;
      recordTypeParams = registries.AST_to_ANF.recordTypeParamsReg;
      sumShapeReg = registries.AST_to_ANF.rcSumShapeReg;
      functionNames = registries.AST_to_ANF.functionNames;
      functionIds = registries.AST_to_ANF.functionIds;
    }
  in
  let anfOptimized =
    if anfOptions.ANFConstants.enableTailRecursionModuloOperation then
      ANFAccumulatorLowering.lower anfOptimizeContext singletonRecursiveNames
        externalOptimizationFunctions anfProgram
    else anfProgram
  in
  let ssaBeforeSpecialization =
    SSAIntrinsics.canonicalize registries.AST_to_ANF.functionIds
      preSpecializationContext.RcTypeFacts.funcReg functions
    |> ConstantData.rewrite registries.AST_to_ANF.functionIds
  in
  let accumulatorStart = elapsed () in
  let initialSSA =
    if anfOptions.ANFConstants.enableTailRecursionModuloOperation then (
      if verbosity >= 1 then
        Output.println "  [ssa.accumulators] SSA Accumulator Lowering...";
      SSAAccumulatorLowering.lower nextFunctionOrdinal anfOptimizeContext
        singletonRecursiveNames externalOptimizationFunctions
        ssaBeforeSpecialization)
    else ssaBeforeSpecialization
  in
  let duration = elapsed () -. accumulatorStart in
  recordPassTiming passTimingRecorder "SSA Accumulator Lowering" duration;
  elapsedDetail true duration;
  if shouldDumpIR verbosity options.dumpANF then (
    Output.println "=== SSA (after accumulator lowering) ===";
    Output.println
      (ANFPrinter.formatSSADump registries.AST_to_ANF.functionNames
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
          PrintInsertion.insertInEntry registries.AST_to_ANF.functionIds
            registries.AST_to_ANF.functionNames preSpecializationContext
            options.nativeLayoutProbe entry initialSSA
        in
        let duration = elapsed () -. start in
        recordPassTiming passTimingRecorder "Print Insertion" duration;
        elapsedDetail true duration;
        if shouldDumpIR verbosity options.dumpANF then (
          Output.println "=== SSA (after Print insertion) ===";
          Output.println
            (ANFPrinter.formatSSADump registries.AST_to_ANF.functionNames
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
  recordPassTiming passTimingRecorder "SSA Optimizations"
    (elapsed () -. ssaOptStart);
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
        inliningConfig externals nonInlineableFunctionNames initialSSA
        ssaBeforeSpecialization
  in
  let inlineElapsed = elapsed () -. inlineStart in
  recordPassTiming passTimingRecorder "SSA Inlining" inlineElapsed;
  elapsedDetail true inlineElapsed;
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
        registries.AST_to_ANF.functionIds externalSSA ssaInlined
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
        ?compiledApart registries.AST_to_ANF.functionNames
        higherOrder.SSAHigherOrderSpecialization.functions
  in
  let specializationElapsed = elapsed () -. specializationStart in
  if specializeInternalSignatures then
    recordPassTiming passTimingRecorder "SSA Direct-Call Specialization"
      specializationElapsed;
  elapsedDetail specializeInternalSignatures specializationElapsed;
  if verbosity >= 1 && not options.disableANFOpt then
    Output.println "  [ssa.escape-analysis] SSA Escape Analysis...";
  let escapeStart = elapsed () in
  let ssaAfterEscape =
    List.map
      (fun ssa ->
        if options.disableANFOpt then ssa
        else
          SSAEscapeAnalysis.optimizeFunction registries.AST_to_ANF.typeReg
            registries.AST_to_ANF.rcSumShapeReg ssa)
      specialization.SSADirectCallSpecialization.functions
  in
  let escapeElapsed = elapsed () -. escapeStart in
  if not options.disableANFOpt then
    recordPassTiming passTimingRecorder "SSA Escape Analysis" escapeElapsed;
  elapsedDetail (not options.disableANFOpt) escapeElapsed;
  let specializedRegistry =
    List.fold_left
      (fun registry (func : SSAANF.functionDef) ->
        (match FunctionIdMap.tryFind func.SSAANF.id registry with
        | Some (name, _) when name <> func.SSAANF.name ->
            Crash.crash
              ("Conflicting SSA function IDs for " ^ name ^ " and "
             ^ func.SSAANF.name)
        | None | Some _ -> ());
        FunctionIdMap.add func.SSAANF.id
          ( func.SSAANF.name,
            AST.TFunction
              ( List.map
                  (fun (parameter : ANF.typedParam) -> parameter.ANF.typ)
                  func.SSAANF.typedParams,
                func.SSAANF.returnType ) )
          registry)
      convResult.AST_to_ANF.funcReg ssaAfterEscape
  in
  let ctx =
    { preSpecializationContext with RcTypeFacts.funcReg = specializedRegistry }
  in
  if verbosity >= 1 then
    Output.println "  [ssa.reference-counts] Reference Count Insertion...";
  let rcStart = elapsed () in
  let loopStates =
    List.map
      (fun ssa ->
        let ordinary, owning =
          if options.disableTCO then
            (RcReturnAnalysis.TempSet.empty, RcReturnAnalysis.TempSet.empty)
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
        if RcReturnAnalysis.TempSet.is_empty owning then (entries, registry)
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
  let ctx = { ctx with RcTypeFacts.funcReg } in
  (* Only user units run list pattern specialization after this pass. *)
  let ownListWalks =
    specializeInternalSignatures
    && not (options.disableInlining || options.disableTCO)
  in
  let ssaAfterRC =
    List.concat_map
      (fun ((ssa : SSAANF.functionDef), frontierParams, owningParams) ->
        match FunctionIdMap.tryFind ssa.SSAANF.id owningEntries with
        | None ->
            [
              RcSSARefCountInsertion.insertBlockLocal ~ownListWalks ctx
                frontierParams RcSSARefCountInsertion.Plain ssa;
            ]
        | Some owning ->
            let borrowing =
              RcSSARefCountInsertion.insertBlockLocal ~ownListWalks ctx
                frontierParams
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
                RcSSARefCountInsertion.insertBlockLocal ~ownListWalks ctx owningParams
                  (RcSSARefCountInsertion.OwningEntry ssa.SSAANF.id) owning;
              ]
            else [ borrowing ])
      loopStates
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
  Ok (initialSSA, ssaAfterRC, typeMap, initialSummary)
