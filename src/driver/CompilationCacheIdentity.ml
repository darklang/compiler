(* CompilationCacheIdentity.ml - Define stable dependency and native-code cache identities. *)
[@@@warning "-30"]

type 'a comparer = { equals : 'a -> 'a -> bool; getHashCode : 'a -> int }

let wrap32 value = Int32.to_int value

let addHash hash value =
  wrap32
    (Int32.logxor (Int32.mul (Int32.of_int hash) 397l) (Int32.of_int value))

let idHash id =
  let ordinal = AST.functionIdValue id in
  wrap32
    (Int32.logxor (Int64.to_int32 ordinal)
       (Int64.to_int32 (Int64.shift_right_logical ordinal 32)))

(* OCaml hashes a string's complete bytes, but only a bounded number of array
   elements. Hashing decoded unit arrays made long shared-prefix function
   names collide, defeating the source's name-indexed cache fast path. These
   function-key equality contracts compare the complete stored strings, so
   the runtime-local byte hash is congruent with equality without decoding. *)
let stringHash value = Hashtbl.hash value

let optionEqual equal left right =
  match (left, right) with
  | None, None -> true
  | Some left, Some right -> equal left right
  | None, Some _ | Some _, None -> false

let canonicalStringMap entries =
  StringOrder.Map.of_seq (StringOrder.Map.to_seq entries)

let canonicalFunctionMap entries =
  FunctionIdMap.ofSeq (FunctionIdMap.toSeq entries)

module Functions = SpecializationIdentity.FunctionSet

(* Normalize ordered containers before structural equality. Their balancing
   history is irrelevant to structural map/set equality. No producer object is replaced
   at the reference-identity comparison boundaries below. *)
let canonicalReleaseSummary (value : LIR.arm64ReleasePlanSummary) =
  {
    value with
    LIR.listDecHelperLabels =
      StringOrder.Set.of_seq
        (StringOrder.Set.to_seq value.LIR.listDecHelperLabels);
    plannedListDecHelpers = canonicalStringMap value.LIR.plannedListDecHelpers;
    dictDecHelperLabels =
      StringOrder.Set.of_seq
        (StringOrder.Set.to_seq value.LIR.dictDecHelperLabels);
    plannedDictDecHelpers = canonicalStringMap value.LIR.plannedDictDecHelpers;
  }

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
               LIR.releasePlanMemoKeys =
                 LIR.RcReleasePlanMemoKeySet.of_seq
                   (LIR.RcReleasePlanMemoKeySet.to_seq
                      helper.LIR.releasePlanMemoKeys);
             })
           value.LIR.plannedGenericDecHelpers);
    plannedDictDecHelpers = canonicalStringMap value.LIR.plannedDictDecHelpers;
    dictDecHelperLabels =
      StringOrder.Set.of_seq
        (StringOrder.Set.to_seq value.LIR.dictDecHelperLabels);
    releasePlanSummaries =
      LIR.ReleasePlanSummaryMap.of_seq
        (Seq.map
           (fun (key, summary) -> (key, canonicalReleaseSummary summary))
           (LIR.ReleasePlanSummaryMap.to_seq value.LIR.releasePlanSummaries));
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

let canonicalRegistries (value : AST_to_ANF.registries) =
  {
    AST_to_ANF.scopeContracts =
      canonicalFunctionMap
        (FunctionIdMap.map
           (fun _ (contract : Destruction.functionScopeContract) ->
             {
               contract with
               Destruction.calls =
                 Functions.of_seq (Functions.to_seq contract.Destruction.calls);
             })
           value.AST_to_ANF.scopeContracts);
    inertFunctionScopes =
      Functions.of_seq (Functions.to_seq value.AST_to_ANF.inertFunctionScopes);
    typeReg = canonicalStringMap value.AST_to_ANF.typeReg;
    typeNames =
      {
        CheckedAST.typeNames =
          CheckedAST.TypeIdMap.of_seq
            (CheckedAST.TypeIdMap.to_seq
               value.AST_to_ANF.typeNames.CheckedAST.typeNames);
      };
    recordFieldsReg = canonicalStringMap value.AST_to_ANF.recordFieldsReg;
    recordTypeParamsReg =
      canonicalStringMap value.AST_to_ANF.recordTypeParamsReg;
    variantLookup = canonicalStringMap value.AST_to_ANF.variantLookup;
    sumMetadata =
      {
        LoweringPrimitives.names =
          StringOrder.Set.of_seq
            (StringOrder.Set.to_seq
               value.AST_to_ANF.sumMetadata.LoweringPrimitives.names);
        cases =
          canonicalStringMap
            (StringOrder.Map.map canonicalStringMap
               value.AST_to_ANF.sumMetadata.LoweringPrimitives.cases);
      };
    rcSumShapeReg =
      canonicalStringMap
        (StringOrder.Map.map
           (fun (shape : MemoryModel.rcSumShapeInfo) ->
             {
               shape with
               MemoryModel.unaryPayloadTags =
                 MemoryModel.IntSet.of_seq
                   (MemoryModel.IntSet.to_seq shape.MemoryModel.unaryPayloadTags);
             })
           value.AST_to_ANF.rcSumShapeReg);
    funcReg = canonicalFunctionMap value.AST_to_ANF.funcReg;
    functionIds = canonicalStringMap value.AST_to_ANF.functionIds;
    functionNames = canonicalFunctionMap value.AST_to_ANF.functionNames;
    funcParams = canonicalStringMap value.AST_to_ANF.funcParams;
    moduleRegistry = canonicalStringMap value.AST_to_ANF.moduleRegistry;
    recursiveMembers = canonicalFunctionMap value.AST_to_ANF.recursiveMembers;
  }

(* The finalized immutable LIR object is the version token. A function cache
   hit retains that object, while a changed body produces another one. The
   target and options complete the identity without hashing a whole LIR body
   on every session-cache lookup. *)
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
  arm64Writes : ARM64CalleeClobbers.writes option;
  x64Writes : X64CalleeClobbers.writes option;
}

(* Cache reuse depends on the facts a pass can observe. A new producer body
   with identical facts leaves its callers' optimized output unchanged. *)
type functionSummaryFacts = {
  purity : MIROptimizationFacts.puritySummary;
  constantReturn : (AST.semanticType * MIR.operand) option;
  arm64Writes : ARM64CalleeClobbers.writes option;
  x64Writes : X64CalleeClobbers.writes option;
}

let summaryFacts (summary : functionSummary) : functionSummaryFacts =
  {
    purity = summary.purity;
    constantReturn = summary.constantReturn;
    arm64Writes = summary.arm64Writes;
    x64Writes = summary.x64Writes;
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

let equalFacts (left : functionSummaryFacts) (right : functionSummaryFacts) =
  left.purity = right.purity
  && optionEqual equalConstant left.constantReturn right.constantReturn
  && left.arm64Writes = right.arm64Writes
  && left.x64Writes = right.x64Writes

let functionSummaryEquals (left : functionSummary) (right : functionSummary) =
  optionEqual functionVersionEquals left.version right.version
  && equalFacts (summaryFacts left) (summaryFacts right)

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

type ssaDependencyKey = {
  definitions : string;
  localRegistries : AST_to_ANF.registries;
  nonInlineableFunctionNames : Functions.t;
}

(* OCaml structural equality equates the two floating-point zeros.
   Checked definitions are acyclic data. Their exact bytes preserve all
   literal bits, including those in patterns, independently of sharing. *)
let ssaDependencyKey functions localRegistries nonInlineableFunctionNames =
  {
    definitions = Marshal.to_string functions [ Marshal.No_sharing ];
    localRegistries;
    nonInlineableFunctionNames;
  }

let ssaDependencyKeyComparer : ssaDependencyKey comparer =
  {
    equals =
      (fun left right ->
        String.equal left.definitions right.definitions
        && canonicalRegistries left.localRegistries
           = canonicalRegistries right.localRegistries
        && Functions.equal left.nonInlineableFunctionNames
             right.nonInlineableFunctionNames);
    getHashCode =
      (fun key ->
        let hash = stringHash key.definitions in
        Functions.fold
          (fun id hash -> addHash hash (idHash id))
          key.nonInlineableFunctionNames hash);
  }

type compiledDependencyConfig = {
  target : Platform.target;
  options : CompilerOptions.compilerOptions;
  nonInlineableFunctionNames : Functions.t;
  knownSummaries : functionSummaryFacts FunctionIdMap.t;
}

let compiledDependencyConfigComparer : compiledDependencyConfig comparer =
  {
    equals =
      (fun left right ->
        left.target = right.target
        && left.options = right.options
        && Functions.equal left.nonInlineableFunctionNames
             right.nonInlineableFunctionNames
        && FunctionIdMap.count left.knownSummaries
           = FunctionIdMap.count right.knownSummaries
        && FunctionIdMap.forall
             (fun id facts ->
               Option.fold ~none:false ~some:(equalFacts facts)
                 (FunctionIdMap.tryFind id right.knownSummaries))
             left.knownSummaries);
    getHashCode =
      (fun key ->
        Hashtbl.hash
          ( key.target,
            key.options,
            Functions.elements key.nonInlineableFunctionNames,
            FunctionIdMap.toList key.knownSummaries ));
  }

type callAwareLirFunctionKey = {
  base : LIR.functionDef;
  callees : ARM64CalleeClobbers.writes FunctionIdMap.t;
}

let callAwareLirFunctionKeyComparer : callAwareLirFunctionKey comparer =
  {
    equals =
      (fun left right ->
        left.base == right.base
        && FunctionIdMap.toList left.callees
           = FunctionIdMap.toList right.callees);
    getHashCode =
      (fun key ->
        addHash
          (stringHash key.base.LIR.name)
          (Hashtbl.hash (FunctionIdMap.toList key.callees)));
  }

type finalizedArm64LirFunctionKey = {
  base : LIR.functionDef;
  helperIds : AST.functionId StringOrder.Map.t;
}

let finalizedArm64LirFunctionKeyComparer : finalizedArm64LirFunctionKey comparer
    =
  {
    equals =
      (fun left right ->
        left.base == right.base
        && StringOrder.Map.equal ( = ) left.helperIds right.helperIds);
    getHashCode =
      (fun key ->
        StringOrder.Map.fold
          (fun label id hash ->
            addHash (addHash hash (stringHash label)) (idHash id))
          key.helperIds
          (stringHash key.base.LIR.name));
  }

type arm64MetadataGroupKey = { functions : LIR.functionDef list }

let sameFunctionObjects left right =
  List.length left = List.length right && List.for_all2 ( == ) left right

let functionObjectsHash functions =
  List.fold_left
    (fun hash (func : LIR.functionDef) ->
      addHash hash (stringHash func.LIR.name))
    17 functions

let arm64MetadataGroupKeyComparer : arm64MetadataGroupKey comparer =
  {
    equals =
      (fun left right -> sameFunctionObjects left.functions right.functions);
    getHashCode = (fun key -> functionObjectsHash key.functions);
  }

type arm64FunctionGroupKey = {
  functions : LIR.functionDef list;
  target : ARM64.targetConfig;
  options : ARM64CodeGenTypes.codeGenOptions;
}

let arm64FunctionGroupKeyComparer : arm64FunctionGroupKey comparer =
  {
    equals =
      (fun left right ->
        left.target = right.target
        && left.options = right.options
        && sameFunctionObjects left.functions right.functions);
    getHashCode =
      (fun key ->
        addHash
          (functionObjectsHash key.functions)
          (Hashtbl.hash (key.target, key.options)));
  }

type arm64HelperCacheKey = {
  target : ARM64.targetConfig;
  options : ARM64CodeGenTypes.codeGenOptions;
  helper : Backend_Arm64_CodeGen.helperCacheKey;
}

let arm64HelperCacheKeyComparer : arm64HelperCacheKey comparer =
  { equals = ( = ); getHashCode = Hashtbl.hash }

let mergeMirRegistryOverlay baseRegistry overlay =
  StringOrder.Map.fold
    (fun name value merged -> StringOrder.Map.add name value merged)
    overlay baseRegistry

let projectMirRegistryOverlay (baseVariants, baseRecords) localVariantLookup
    localRecordFields =
  let localVariants = ANF_to_MIR.buildVariantRegistry localVariantLookup in
  let localRecords = ANF_to_MIR.buildRecordRegistry localRecordFields in
  ( mergeMirRegistryOverlay baseVariants localVariants,
    mergeMirRegistryOverlay baseRecords localRecords )
