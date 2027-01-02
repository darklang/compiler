(* X64ListReferenceCounts.ml - Generate tagged-list retain and iterative destruction helpers. *)
[@@@warning "-4"]

open X64Operands
open X64CodeGenTypes
open X64ReleaseSelection
open FieldReferenceCounts

(*
   TaggedList RefCountDec Helper (skew-list iterative DFS)
*)
type listLeafPayloadRelease =
  | NoLeafPayloadRelease
  | FixedBlockPlannedLeafPayload of int * MemoryModel.rcReleasePlan
  | RecursivePlannedLeafPayload of AST.semanticType
  | ListLeafPayload
  | PlannedListLeafPayload of MemoryModel.rcReleasePlan
  | ClosureLeafPayload
  | DictLeafPayload
  | DictListLeafPayload
  | PlannedDictLeafPayload of MemoryModel.rcReleasePlan
  | DynamicBufferLeafPayload
  | DynamicIntLeafPayload

(* Retain and release use the same trailing count offsets. The tag is in
   [0,7], so two comparisons can distinguish the three skew node kinds
   after rejecting zero. Every arm must transfer control away. *)
let dispatchNode label tag invalid arm =
  let open X86_64 in
  let digit = label "digit"
  and leaf = label "leaf"
  and branch = label "branch" in
  let vector = label "vector" and inner = label "vector_node" in
  [
    AND_imm (tag, 7l);
    Jcc (EQ, invalid);
    CMP_imm (tag, 1l);
    Jcc (EQ, digit);
    CMP_imm (tag, 3l);
    Jcc (B, leaf);
    Jcc (EQ, branch);
    CMP_imm (tag, 5l);
    Jcc (B, vector);
    Jcc (EQ, inner);
    CMP_imm (tag, 6l);
    Jcc (NE, invalid);
  ]
  @ arm `VectorLeaf 264 @ [ Label digit ] @ arm `Digit 32 @ [ Label leaf ]
  @ arm `Leaf 8 @ [ Label branch ] @ arm `Branch 24 @ [ Label vector ]
  @ arm `Vector 32 @ [ Label inner ] @ arm `VectorNode 264

(* RAX holds the current tagged pointer, RDI the node address, and RCX
   counts pending children on the machine stack. Only managed payloads need
   R12 and R13 to preserve the node kind and address across destructors. *)
let generateListRefCountDecHelperWith helperLabel enableLeakCheck recordRegistry
    sumShapeRegistry leafPayloadRelease =
  let label name = helperLabel ^ "_" ^ name in
  let helperCtx =
    {
      functionName = helperLabel;
      stackSize = 0;
      usedCalleeSaved = [];
      enableLeakCheck;
      recordRegistry;
      sumShapeRegistry;
      profile = false;
      profiledFn = false;
      functionNames = FunctionIdMap.empty;
    }
  in
  let leakDec = genLeakCounterDec helperCtx in
  let open X86_64 in
  let loopCheck = label "loop_check" in
  let popOrRet = label "pop_or_ret" in
  let helperRet = label "ret" in
  let empty = label "empty" in
  let visitPair = label "visit_pair" in
  let vnodeLoop = label "vnode_loop" in
  let vnodeDone = label "vnode_done" in
  let vleafNext = label "vleaf_next" in
  let vleafDone = label "vleaf_done" in
  let releaseValue = label "release_value" in
  let releasePayloadAt = label "release_payload_at" in
  let leafPayloadDone = label "leaf_payload_done" in
  let collectBranch = label "collect_branch" in
  let pushChild = [ PUSH R8; ADD_imm (RCX, 1l) ] in
  let callPayloadHelper target =
    [ PUSH RCX; MOV_load (RAX, RDI, 0l); CALL target; POP RCX ]
  in
  let releaseLeafPayload =
    match leafPayloadRelease with
    | NoLeafPayloadRelease -> []
    | ListLeafPayload ->
        [ MOV_load (R8, RDI, 0l); TEST_reg (R8, R8); Jcc (EQ, leafPayloadDone) ]
        @ pushChild @ [ Label leafPayloadDone ]
    | PlannedListLeafPayload plan ->
        callPayloadHelper (listDecHelperForReleasePlan plan)
    | ClosureLeafPayload -> callPayloadHelper closureRefCountDecHelperLabel
    | DictLeafPayload -> callPayloadHelper dictRefCountDecHelperLabel
    | DictListLeafPayload ->
        callPayloadHelper dictRefCountDecListValueHelperLabel
    | PlannedDictLeafPayload plan ->
        callPayloadHelper (dictDecHelperForReleasePlan plan)
    | DynamicBufferLeafPayload ->
        [
          MOV_load (R8, RDI, 0l);
          TEST_reg (R8, R8);
          Jcc (EQ, leafPayloadDone);
          MOV_reg (R10, R8);
          MOV_load (R9, R10, 0l);
        ]
        @ loadImm64 scratch 0x7FFFFFFFFFFFFFFFL
        @ [
            CMP_reg (R9, scratch);
            Jcc (EQ, leafPayloadDone);
            SUB_imm (R9, 1l);
            MOV_store (R10, 0l, R9);
            TEST_reg (R9, R9);
            Jcc (NE, leafPayloadDone);
          ]
        @ genBufferRecycle R10 @ leakDec @ [ Label leafPayloadDone ]
    | DynamicIntLeafPayload ->
        [
          MOV_load (R8, RDI, 0l);
          TEST_reg (R8, R8);
          Jcc (EQ, leafPayloadDone);
          MOV_reg (R10, R8);
          AND_imm (R10, 1l);
          Jcc (NE, leafPayloadDone);
          MOV_reg (R10, R8);
          MOV_load (R9, R10, 0l);
        ]
        @ loadImm64 scratch 0x7FFFFFFFFFFFFFFFL
        @ [
            CMP_reg (R9, scratch);
            Jcc (EQ, leafPayloadDone);
            SUB_imm (R9, 1l);
            MOV_store (R10, 0l, R9);
            TEST_reg (R9, R9);
            Jcc (NE, leafPayloadDone);
          ]
        @ genBufferRecycle R10 @ leakDec @ [ Label leafPayloadDone ]
    | FixedBlockPlannedLeafPayload (payloadSize, releasePlan) ->
        MOV_load (R8, RDI, 0l)
        :: genRefCountDecGenericOutlined helperCtx R8 payloadSize
             (Some releasePlan)
    | RecursivePlannedLeafPayload sourceType ->
        callPayloadHelper (recursiveNominalRefCountDecHelperLabel sourceType)
  in
  let managed = releaseLeafPayload <> [] in
  let recycle offset next =
    recycleFixedBlock helperCtx RDI R9 offset @ [ JMP next ]
  in
  (* Load both edges before overwriting the first word with the free-list link. *)
  let pair first second offset =
    [ MOV_load (RAX, RDI, first); MOV_load (R8, RDI, second) ]
    @ recycle offset visitPair
  in
  let destroy kind offset =
    match kind with
    | `Digit -> pair 16l 24l offset
    | `Vector -> MOV_load (RAX, RDI, 16l) :: recycle offset loopCheck
    | `VectorNode ->
        (* Keep the first child in RAX, pushing the other occupied slots. *)
        [
          MOV_load (R10, RDI, 0l);
          XOR_reg (RAX, RAX);
          TEST_reg (R10, R10);
          Jcc (EQ, vnodeDone);
          MOV_load (RAX, RDI, 8l);
          LEA (RSI, RDI, 16l);
          Label vnodeLoop;
          SUB_imm (R10, 1l);
          Jcc (EQ, vnodeDone);
          MOV_load (R8, RSI, 0l);
          ADD_imm (RSI, 8l);
        ]
        @ pushChild
        @ [ JMP vnodeLoop; Label vnodeDone ]
        @ recycle offset loopCheck
    | `Branch when not managed -> pair 8l 16l offset
    | (`Leaf | `VectorLeaf) when not managed -> recycle offset popOrRet
    | `Leaf | `Branch | `VectorLeaf -> [ JMP releaseValue ]
  in
  (* Empty lists and bare tags need neither a work stack nor saved registers. *)
  [ Label helperLabel; CMP_imm (RAX, 8l); Jcc (B, empty) ]
  @ (if managed then [ PUSH R12; PUSH R13 ] else [])
  @ [
      XOR_reg (RCX, RCX);
      Label loopCheck;
      MOV_reg (RDI, RAX);
      AND_imm (RDI, -8l);
      CMP_reg (RDI, freeListBase);
      Jcc (B, popOrRet);
      CMP_reg (RDI, heapPtr);
      Jcc (AE, popOrRet);
    ]
  @ dispatchNode label RAX popOrRet (fun kind offset ->
      [ SUB_mem_imm (RDI, Int32.of_int offset, 1l); Jcc (NE, popOrRet) ]
      @ destroy kind offset)
  (* A digit always has a tree but may have no remaining spine. *)
  @ [ Label visitPair; TEST_reg (R8, R8); Jcc (EQ, loopCheck) ]
  @ pushChild @ [ JMP loopCheck ]
  @ (if not managed then []
     else
       [
         Label releaseValue;
         MOV_reg (R12, RAX);
         MOV_reg (R13, RDI);
         CMP_imm (R12, 6l);
         Jcc (NE, releasePayloadAt);
         (* A dead vector leaf's count word starts at zero. Use it as the
         next slot index across payload calls and queued nested lists. *)
         Label vleafNext;
         MOV_load (R9, R13, 264l);
         MOV_load (R10, R13, 0l);
         CMP_reg (R9, R10);
         Jcc (GE, vleafDone);
         LEA_index (RDI, R13, R9, 8, 8l);
         ADD_mem_imm (R13, 264l, 1l);
         Label releasePayloadAt;
       ]
       @ releaseLeafPayload
       @ [
           MOV_reg (RDI, R13);
           CMP_imm (R12, 6l);
           Jcc (EQ, vleafNext);
           CMP_imm (R12, 3l);
           Jcc (EQ, collectBranch);
         ]
       @ recycle 8 popOrRet @ [ Label collectBranch ] @ pair 8l 16l 24
       @ [ Label vleafDone ] @ recycle 264 popOrRet)
  @ [
      Label popOrRet;
      TEST_reg (RCX, RCX);
      Jcc (EQ, helperRet);
      POP RAX;
      SUB_imm (RCX, 1l);
      JMP loopCheck;
      Label helperRet;
    ]
  @ (if managed then [ POP R13; POP R12 ] else [])
  @ [ Label empty; RET ]

let listRefCountDecHelperSpecs : (string * listLeafPayloadRelease) list =
  [
    (listRefCountDecHelperLabel, NoLeafPayloadRelease);
    (listRefCountDecListHelperLabel, ListLeafPayload);
    (listRefCountDecClosureHelperLabel, ClosureLeafPayload);
    (listRefCountDecDictHelperLabel, DictLeafPayload);
    (listRefCountDecDictListHelperLabel, DictListLeafPayload);
    (listRefCountDecDynamicBufferHelperLabel, DynamicBufferLeafPayload);
    (listRefCountDecDynamicIntHelperLabel, DynamicIntLeafPayload);
  ]

let listLeafPayloadNeedsDictDecHelper
    (leafPayloadRelease : listLeafPayloadRelease) : bool =
  match leafPayloadRelease with
  | DictLeafPayload -> true
  | FixedBlockPlannedLeafPayload (_, releasePlan) ->
      MemoryModel.releasePlanContains
        (releasePlanIsRootKind MemoryModel.DictHeap)
        releasePlan
  | RecursivePlannedLeafPayload _ -> false
  | DictListLeafPayload -> false
  | PlannedDictLeafPayload _ -> false
  | NoLeafPayloadRelease | ListLeafPayload | PlannedListLeafPayload _
  | ClosureLeafPayload | DynamicBufferLeafPayload | DynamicIntLeafPayload ->
      false

let listLeafPayloadNeedsDictListValueDecHelper
    (leafPayloadRelease : listLeafPayloadRelease) : bool =
  match leafPayloadRelease with
  | DictListLeafPayload -> true
  | PlannedDictLeafPayload _ -> false
  | FixedBlockPlannedLeafPayload (_, releasePlan) ->
      MemoryModel.releasePlanContains releasePlanIsDictWithListValue releasePlan
  | RecursivePlannedLeafPayload _ -> false
  | NoLeafPayloadRelease | ListLeafPayload | PlannedListLeafPayload _
  | ClosureLeafPayload | DictLeafPayload | DynamicBufferLeafPayload
  | DynamicIntLeafPayload ->
      false

let listLeafPayloadNeedsClosureDecHelper
    (leafPayloadRelease : listLeafPayloadRelease) : bool =
  match leafPayloadRelease with
  | ClosureLeafPayload -> true
  | FixedBlockPlannedLeafPayload (_, releasePlan) ->
      MemoryModel.releasePlanContains
        (releasePlanIsRootKind MemoryModel.ClosureHeap)
        releasePlan
  | RecursivePlannedLeafPayload _ -> false
  | NoLeafPayloadRelease | ListLeafPayload | PlannedListLeafPayload _
  | DictLeafPayload | DictListLeafPayload | PlannedDictLeafPayload _
  | DynamicBufferLeafPayload | DynamicIntLeafPayload ->
      false

let generateNeededListRefCountDecHelpers neededListDecHelperLabels
    plannedListDecHelpers enableLeakCheck recordRegistry sumShapeRegistry =
  let staticHelpers =
    List.concat_map
      (fun (helperLabel, leafPayloadRelease) ->
        if StringOrder.Set.mem helperLabel neededListDecHelperLabels then
          generateListRefCountDecHelperWith helperLabel enableLeakCheck
            recordRegistry sumShapeRegistry leafPayloadRelease
        else [])
      listRefCountDecHelperSpecs
  in
  let plannedHelpers =
    StringOrder.Map.bindings plannedListDecHelpers
    |> List.concat_map (fun (helperLabel, (payloadSize, releasePlan)) ->
        if StringOrder.Set.mem helperLabel neededListDecHelperLabels then
          let leafPayloadRelease =
            match releasePlan with
            | MemoryModel.RecursiveRelease sourceType ->
                RecursivePlannedLeafPayload sourceType
            | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
                PlannedListLeafPayload releasePlan
            | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
                PlannedDictLeafPayload releasePlan
            | _ -> FixedBlockPlannedLeafPayload (payloadSize, releasePlan)
          in
          generateListRefCountDecHelperWith helperLabel enableLeakCheck
            recordRegistry sumShapeRegistry leafPayloadRelease
        else [])
  in
  staticHelpers @ plannedHelpers

let selectedListRefCountDecHelpersNeedDictDecHelper neededListDecHelperLabels =
  List.exists
    (fun (helperLabel, leafPayloadRelease) ->
      StringOrder.Set.mem helperLabel neededListDecHelperLabels
      && listLeafPayloadNeedsDictDecHelper leafPayloadRelease)
    listRefCountDecHelperSpecs

let selectedListRefCountDecHelpersNeedDictListValueDecHelper
    neededListDecHelperLabels =
  List.exists
    (fun (helperLabel, leafPayloadRelease) ->
      StringOrder.Set.mem helperLabel neededListDecHelperLabels
      && listLeafPayloadNeedsDictListValueDecHelper leafPayloadRelease)
    listRefCountDecHelperSpecs

let selectedListRefCountDecHelpersNeedClosureDecHelper neededListDecHelperLabels
    =
  List.exists
    (fun (helperLabel, leafPayloadRelease) ->
      StringOrder.Set.mem helperLabel neededListDecHelperLabels
      && listLeafPayloadNeedsClosureDecHelper leafPayloadRelease)
    listRefCountDecHelperSpecs

(* ============================================================================ *)
(* TaggedList RefCountInc Helper (increment root node refcount only) *)
(* ============================================================================ *)

(* Label for the shared list refcount inc helper function *)
let listRefCountIncHelperLabel = "__dark_list_rc_inc_helper"

(* Generate the TaggedList RefCountInc helper function. *)
(* Called via CALL with the tagged list pointer in RAX. *)
(* Just increments the refcount of the root node (no recursion). *)
(* Clobbers only RAX and RCX, so call sites save just those two. *)
let generateListRefCountIncHelper () =
  let label name = "__dark_list_rc_inc_" ^ name in
  let helperRet = label "ret" in
  let open X86_64 in
  [
    Label listRefCountIncHelperLabel;
    (* Reject empty lists and bare tags, including the sum sentinel 4. *)
    CMP_imm (RAX, 8l);
    Jcc (B, helperRet);
    MOV_reg (RCX, RAX);
    AND_imm (RAX, -8l);
  ]
  @ dispatchNode label RCX helperRet (fun _ offset ->
      [ ADD_mem_imm (RAX, Int32.of_int offset, 1l); RET ])
  @ [ Label helperRet; RET ]
