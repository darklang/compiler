(* FunctionSummary.ml - Direct-call facts produced by lowering each component. *)
[@@@warning "-30"]

let optionEqual equal left right =
  match (left, right) with
  | None, None -> true
  | Some left, Some right -> equal left right
  | None, Some _ | Some _, None -> false

let canonicalStringMap entries =
  StringOrder.Map.of_seq (StringOrder.Map.to_seq entries)

let canonicalRequirements (value : LIR.arm64RcHelperRequirements) =
  {
    value with
    LIR.listDecHelperLabels =
      StringOrder.Set.of_seq
        (StringOrder.Set.to_seq value.LIR.listDecHelperLabels);
    plannedListDecHelpers = canonicalStringMap value.LIR.plannedListDecHelpers;
    plannedGenericDecHelpers =
      canonicalStringMap
        (StringOrder.Map.map
           (fun (helper : LIR.arm64PlannedGenericDecHelper) ->
             {
               helper with
               LIR.releasePlanIdentities =
                 LIR.RcReleasePlanIdentitySet.of_seq
                   (LIR.RcReleasePlanIdentitySet.to_seq
                      helper.LIR.releasePlanIdentities);
             })
           value.LIR.plannedGenericDecHelpers);
    plannedDictDecHelpers = canonicalStringMap value.LIR.plannedDictDecHelpers;
    dictDecHelperLabels =
      StringOrder.Set.of_seq
        (StringOrder.Set.to_seq value.LIR.dictDecHelperLabels);
  }

let canonicalCodegenFacts (value : LIR.functionCodegenFacts) =
  {
    value with
    LIR.recursiveReleaseTypes =
      MemoryPlanning.SemanticTypeSet.of_seq
        (MemoryPlanning.SemanticTypeSet.to_seq value.LIR.recursiveReleaseTypes);
    refCountDecRequirements =
      LIR.RefCountDecRequirementMap.of_seq
        (LIR.RefCountDecRequirementMap.to_seq value.LIR.refCountDecRequirements);
    refCountIncRequirements =
      LIR.RcKindSet.of_seq
        (LIR.RcKindSet.to_seq value.LIR.refCountIncRequirements);
    rawSlotInitTypes =
      MemoryPlanning.SemanticTypeSet.of_seq
        (MemoryPlanning.SemanticTypeSet.to_seq value.LIR.rawSlotInitTypes);
    arm64RawSlotInitRetainTargets =
      Option.map
        (fun entries ->
          LIR.SemanticTypeMap.of_seq (LIR.SemanticTypeMap.to_seq entries))
        value.LIR.arm64RawSlotInitRetainTargets;
    arm64RcHelperRequirements =
      Option.map canonicalRequirements value.LIR.arm64RcHelperRequirements;
    arm64GenericHelperIds = canonicalStringMap value.LIR.arm64GenericHelperIds;
  }

let canonicalLirFunction (func : LIR.functionDef) =
  {
    func with
    LIR.cfg =
      {
        func.LIR.cfg with
        LIR.blocks =
          LIR.LabelMap.of_seq (LIR.LabelMap.to_seq func.LIR.cfg.LIR.blocks);
      };
    codegenFacts = Option.map canonicalCodegenFacts func.LIR.codegenFacts;
  }

let lirFunctionEquals left right =
  canonicalLirFunction left = canonicalLirFunction right

type functionVersion = {
  unitName : string;
  functionId : AST.functionId;
  target : Platform.target;
  options : CompilerOptions.compilerOptions;
  body : LIR.functionDef;
}

let functionVersion unitName functionId target options body =
  { unitName; functionId; target; options; body }

let functionVersionEquals left right =
  left.unitName = right.unitName
  && left.functionId = right.functionId
  && left.target = right.target
  && left.options = right.options
  && left.body == right.body

(* The catalog indexes by canonical ID for direct-call lookup, while Version
   retains the exact producer identity. None marks a collision or ambiguity. *)
type functionSummary = {
  version : functionVersion option;
  purity : MIROptimizationFacts.puritySummary;
  constantReturn : (AST.semanticType * MIR.operand) option;
  freshResult : MIRKnownCounts.storage option;
  arm64Writes : ARM64CalleeClobbers.writes option;
  x64Writes : X64CalleeClobbers.writes option;
}

(* An explicit pessimistic result for a direct callee whose body is unavailable
   or whose canonical ID resolves to more than one body. *)
let unknownSummary : functionSummary =
  {
    version = None;
    purity =
      {
        MIROptimizationFacts.observableEffects = true;
        readsMutableState = true;
        mayTrap = true;
        mayDiverge = true;
      };
    constantReturn = None;
    freshResult = None;
    arm64Writes = None;
    x64Writes = None;
  }

let equalConstant (leftType, left) (rightType, right) =
  leftType = rightType
  &&
  match (left, right) with
  | MIR.FloatSymbol a, MIR.FloatSymbol b ->
      Int64.bits_of_float a = Int64.bits_of_float b
  | _ -> left = right
[@@warning "-4"]

let equalFacts (left : functionSummary) (right : functionSummary) =
  left.purity = right.purity
  && optionEqual equalConstant left.constantReturn right.constantReturn
  && left.freshResult = right.freshResult
  && left.arm64Writes = right.arm64Writes
  && left.x64Writes = right.x64Writes

let functionSummaryEquals (left : functionSummary) (right : functionSummary) =
  optionEqual functionVersionEquals left.version right.version
  && equalFacts left right

let mergeFunctionSummaries left right =
  FunctionIdMap.fold
    (fun summaries id summary ->
      match FunctionIdMap.tryFind id summaries with
      | None -> FunctionIdMap.add id summary summaries
      | Some existing
        when functionSummaryEquals existing summary
             && Option.is_some summary.version ->
          summaries
      | Some _ -> FunctionIdMap.add id unknownSummary summaries)
    left right

let mergeMirRegistryOverlay baseRegistry overlay =
  StringOrder.Map.fold
    (fun name value merged -> StringOrder.Map.add name value merged)
    overlay baseRegistry

let projectMirRegistryOverlay (baseVariants, baseRecords) localVariantLookup
    localRecordFields =
  let localVariants = SSA_to_MIR.buildVariantRegistry localVariantLookup in
  let localRecords = SSA_to_MIR.buildRecordRegistry localRecordFields in
  ( mergeMirRegistryOverlay baseVariants localVariants,
    mergeMirRegistryOverlay baseRecords localRecords )
