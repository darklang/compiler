(*
   ARM64ListReferenceCounts.ml - Generate tagged-list retain and iterative destruction helpers.
*)
[@@@warning "-4"]

let isEmpty xs = xs = []

let int16 value =
  let low = value land 65535 in
  if low >= 32768 then low - 65536 else low

let uint16 value = value land 65535

open ARM64CodeGenTypes
open HeapAllocation

(* Decode the three low bits of the original pointer directly. Each arm
   returns or branches away. Tags 0 and 7 never access a count word. *)
let dispatchNode label pointer otherwise arm =
  let open Symbolic in
  let split bit name zero one =
    let target = label name in
    [ TBNZ_label (pointer, bit, target) ] @ zero @ [ Label target ] @ one
  in
  split 2 "vector_tags"
    (split 1 "tree_tags"
       (TBZ_label (pointer, 0, otherwise) :: arm `Digit 32)
       (split 0 "branch" (arm `Leaf 8) (arm `Branch 24)))
    (split 1 "vector_leaf_tags"
       (split 0 "vector_node" (arm `Vector 32) (arm `VectorNode 264))
       (TBNZ_label (pointer, 0, otherwise) :: arm `VectorLeaf 264))

(* X9 is the tagged pointer. Only reserved scratch registers are clobbered. *)
let generateListRefCountIncHelper () : Symbolic.instr list =
  let open Symbolic in
  let label name = "__dark_list_rc_inc_" ^ name in
  let doneLabel = label "ret" in
  [
    Label listRefCountIncHelperLabel;
    AND_imm (X11, X9, -8L);
    (* A bare tag 4 is the spare-tag sentinel of a sum, not a vector. *)
    CBZ (X11, doneLabel);
  ]
  @ dispatchNode label X9 doneLabel (fun _ offset ->
      [
        LDR (X13, X11, offset);
        ADD_imm (X13, X13, 1);
        STR (X13, X11, offset);
        RET;
      ])
  @ [ Label doneLabel; RET ]

(*
   Only traverse plausible tagged list pointers inside the managed heap range.
   This contiguous all-ones mask is an encodable AArch64 logical immediate.
   Specialized fixed-block helpers can encounter primitive leaves from nested lists.
   Only aligned managed-heap payload pointers have trailing refcounts to decrement.
   Field release may use X8 for nested payloads; reload the leaf payload before freeing it.
   Primitive elements have no payload-release code and cannot clobber the
   current node. Only helpers with actual payload work need X19-X21 or a
   callee-save frame; the separate DFS work stack is unchanged.
   Preserve callee-saved registers used to keep the current node stable
   across payload-release helpers. Pending DFS entries are pushed above.
   X0 = current tagged list pointer to process, X1 = number of pending stack entries.
   Resolve payload size from skew-list node tag.
   Refcount reached zero: collect child pointers for further decref work.
   DIGIT: tree and remaining-spine children at 16 and 24.
   NODE: release the value before collecting structural children because
   payload helpers may use X0 as scratch/work state.
   Leaves are done after payload release. Internal nodes still own two
   complete-tree edges.
   Recycle node memory by payload size class.
*)
let generateListRefCountDecHelperWith (helperLabel : string)
    (ctx : codeGenContext) (leafGenericPayloadSize : int option)
    (leafGenericReleasePlan : MemoryModel.rcReleasePlan option)
    (releaseLeafDynamicBufferPayload : bool) (releaseLeafListPayload : bool)
    (releaseLeafDictPayload : bool) (releaseLeafClosurePayload : bool) :
    Symbolic.instr list =
  let label (name : string) : string =
    Printf.sprintf "%s_%s" helperLabel name
  in
  let leakDec =
    if ctx.options.enableLeakCheck then
      let labelRef = dataLabel leakCounterLabel in
      [
        Symbolic.ADRP (Symbolic.X17, labelRef);
        Symbolic.ADD_label (Symbolic.X17, Symbolic.X17, labelRef);
        Symbolic.LDR (Symbolic.X16, Symbolic.X17, 0);
        Symbolic.SUB_imm (Symbolic.X16, Symbolic.X16, 1);
        Symbolic.STR (Symbolic.X16, Symbolic.X17, 0);
      ]
    else []
  in
  let addChild (suffix : string) : Symbolic.instr list =
    let doneLabel = label (Printf.sprintf "child_done_%s" suffix) in
    let pushLabel = label (Printf.sprintf "child_push_%s" suffix) in
    (* The traversal validates each candidate's tag and heap address when it
       takes the candidate from X0 or the work stack. *)
    [
      Symbolic.CBZ (Symbolic.X8, doneLabel);
      Symbolic.CBNZ (Symbolic.X0, pushLabel);
      Symbolic.MOV_reg (Symbolic.X0, Symbolic.X8);
      Symbolic.B_label doneLabel;
      Symbolic.Label pushLabel;
    ]
    @ ARM64EmitReferenceCounts.pushChild Symbolic.X8
    @ [ Symbolic.Label doneLabel ]
  in
  let loopCheck = label "loop_check" in
  let popOrRet = label "pop_or_ret" in
  let helperRet = label "ret" in
  let invalidTag = label "invalid_tag" in
  let visitPair = label "visit_pair" in
  let collectTree = label "collect_tree" in
  let leafPayloadDone = label "leaf_payload_done" in
  let freeNode = label "free_node" in
  let collectVNode = label "collect_vnode" in
  let vnodeLoop = label "vnode_loop" in
  let vnodeDone = label "vnode_done" in
  let collectLeaf = label "collect_leaf" in
  let vleafNext = label "vleaf_next" in
  let vleafElement = label "vleaf_element" in
  let vleafAfter = label "vleaf_after" in
  let vleafDone = label "vleaf_done" in
  let releasePayloadAt = label "release_payload_at" in
  let releaseClosurePayload =
    [
      Symbolic.LDR (Symbolic.X8, Symbolic.X3, 0);
      Symbolic.CBZ (Symbolic.X8, leafPayloadDone);
      Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -96);
      Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.STR (Symbolic.X30, Symbolic.SP, 80);
      Symbolic.MOV_reg (Symbolic.X0, Symbolic.X8);
      Symbolic.BL closureRefCountDecHelperLabel;
      Symbolic.LDR (Symbolic.X30, Symbolic.SP, 80);
      Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 96);
      Symbolic.Label leafPayloadDone;
    ]
  in
  let releaseDynamicBufferPayload =
    let refcountUpdate = releaseBufferCount Symbolic.X12 Symbolic.X14 leakDec in
    let taggedGuard =
      if helperLabel = listRefCountDecBlobHelperLabel then
        [
          Symbolic.AND_imm (Symbolic.X13, Symbolic.X12, 1L);
          Symbolic.CBNZ (Symbolic.X13, leafPayloadDone);
        ]
      else []
    in
    [
      Symbolic.LDR (Symbolic.X12, Symbolic.X3, 0);
      Symbolic.CBZ (Symbolic.X12, leafPayloadDone);
    ]
    @ taggedGuard
    @ [
        Symbolic.CMP_reg (Symbolic.X12, Symbolic.X27);
        Symbolic.B_cond_label (Symbolic.LT, leafPayloadDone);
        Symbolic.CMP_reg (Symbolic.X12, Symbolic.X28);
        Symbolic.B_cond_label (Symbolic.GT, leafPayloadDone);
        Symbolic.LDR (Symbolic.X14, Symbolic.X12, 0);
      ]
    @ ARM64Operands.loadImmediate Symbolic.X15 Int64.max_int
    @ [
        Symbolic.CMP_reg (Symbolic.X14, Symbolic.X15);
        Symbolic.B_cond_label (Symbolic.EQ, leafPayloadDone);
      ]
    @ refcountUpdate
    @ [ Symbolic.Label leafPayloadDone ]
  in
  let releaseRecursivePayload (sourceType : AST.semanticType) =
    [
      Symbolic.LDR (Symbolic.X8, Symbolic.X3, 0);
      Symbolic.CBZ (Symbolic.X8, leafPayloadDone);
      Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -96);
      Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.STR (Symbolic.X30, Symbolic.SP, 80);
      Symbolic.MOV_reg (Symbolic.X0, Symbolic.X8);
      Symbolic.BL (recursiveNominalRefCountDecHelperLabel sourceType);
      Symbolic.LDR (Symbolic.X30, Symbolic.SP, 80);
      Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 96);
      Symbolic.Label leafPayloadDone;
    ]
  in
  let leafListHelperLabelForReleasePlan
      (releasePlan : MemoryModel.rcReleasePlan) : string =
    match releasePlan with
    | MemoryModel.RootRelease
        ( _,
          MemoryModel.TaggedList,
          MemoryModel.TaggedListPayloadRelease elementRelease ) -> (
        match elementRelease with
        | MemoryModel.NoReleasePlan -> listRefCountDecHelperLabel
        | MemoryModel.DynamicBufferRelease MemoryModel.DynamicStringBuffer ->
            listRefCountDecStringHelperLabel
        | MemoryModel.DynamicBufferRelease MemoryModel.DynamicBlobBuffer ->
            listRefCountDecBlobHelperLabel
        | MemoryModel.DynamicBufferRelease MemoryModel.DynamicIntBuffer ->
            listRefCountDecBlobHelperLabel
        | MemoryModel.DynamicBufferRelease _ ->
            Crash.crash
              "list dynamic-buffer release used a fixed-size operation"
        | MemoryModel.RecursiveRelease sourceType ->
            plannedListDecHelperLabelForReleasePlan
              (MemoryModel.RecursiveRelease sourceType)
        | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
            plannedListDecHelperLabelForReleasePlan elementRelease
        | MemoryModel.RootRelease
            ( _,
              MemoryModel.DictHeap,
              MemoryModel.DictPayloadRelease
                (MemoryModel.DynamicBufferRelease _, _) )
        | MemoryModel.RootRelease
            ( _,
              MemoryModel.DictHeap,
              MemoryModel.DictPayloadRelease
                (_, MemoryModel.DynamicBufferRelease _) ) ->
            plannedListDecHelperLabelForReleasePlan elementRelease
        | MemoryModel.RootRelease
            ( _,
              MemoryModel.DictHeap,
              MemoryModel.DictPayloadRelease (key, value) )
          when key <> MemoryModel.NoReleasePlan
               || value <> MemoryModel.NoReleasePlan ->
            plannedListDecHelperLabelForReleasePlan elementRelease
        | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
            listRefCountDecDictHelperLabel
        | MemoryModel.RootRelease (_, MemoryModel.ClosureHeap, _) ->
            listRefCountDecClosureHelperLabel
        | MemoryModel.RootRelease (_, MemoryModel.StreamHeap, _) ->
            plannedListDecHelperLabelForReleasePlan elementRelease
        | MemoryModel.RootRelease (_, MemoryModel.GenericHeap, _) ->
            plannedListDecHelperLabelForReleasePlan elementRelease)
    | _ -> listRefCountDecHelperLabel
  in
  let leafDictHelperLabelForReleasePlan
      (releasePlan : MemoryModel.rcReleasePlan) : string =
    match releasePlan with
    | (MemoryModel.RootRelease
         ( _,
           MemoryModel.DictHeap,
           MemoryModel.DictPayloadRelease (MemoryModel.DynamicBufferRelease _, _)
         ) as dictReleasePlan)
    | (MemoryModel.RootRelease
         ( _,
           MemoryModel.DictHeap,
           MemoryModel.DictPayloadRelease (_, MemoryModel.DynamicBufferRelease _)
         ) as dictReleasePlan) ->
        plannedDictDecHelperLabelForReleasePlan dictReleasePlan
    | MemoryModel.RootRelease
        ( _,
          MemoryModel.DictHeap,
          MemoryModel.DictPayloadRelease
            (_, MemoryModel.RootRelease (_, MemoryModel.TaggedList, _)) ) ->
        dictRefCountDecListValueHelperLabel
    | MemoryModel.RootRelease
        ( _,
          MemoryModel.DictHeap,
          MemoryModel.DictPayloadRelease
            (_, MemoryModel.RootRelease (_, MemoryModel.DictHeap, _)) ) ->
        dictRefCountDecDictValueHelperLabel
    | MemoryModel.RootRelease
        (_, MemoryModel.DictHeap, MemoryModel.DictPayloadRelease (key, value))
      when key <> MemoryModel.NoReleasePlan
           || value <> MemoryModel.NoReleasePlan ->
        plannedDictDecHelperLabelForReleasePlan releasePlan
    | _ -> dictRefCountDecHelperLabel
  in
  let releaseLeafDictPayloadWithHelper (dictHelperLabel : string) =
    [
      Symbolic.LDR (Symbolic.X8, Symbolic.X3, 0);
      Symbolic.CBZ (Symbolic.X8, leafPayloadDone);
      Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -96);
      Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.STR (Symbolic.X30, Symbolic.SP, 80);
      Symbolic.MOV_reg (Symbolic.X0, Symbolic.X8);
      Symbolic.BL dictHelperLabel;
      Symbolic.LDR (Symbolic.X30, Symbolic.SP, 80);
      Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 96);
      Symbolic.Label leafPayloadDone;
    ]
  in
  let releasePlanDynamicBufferFieldFrom (baseReg : Symbolic.reg)
      (fieldOffset : int) (path : string) (operation : MemoryModel.rcOperation)
      : Symbolic.instr list =
    let fieldDone =
      label (Printf.sprintf "leaf_plan_dynamic_%s_%d_done" path fieldOffset)
    in
    let refcountUpdate = releaseBufferCount Symbolic.X12 Symbolic.X14 leakDec in
    let taggedGuard =
      match operation with
      | MemoryModel.DynamicIntBuffer ->
          [
            Symbolic.AND_imm (Symbolic.X13, Symbolic.X12, 1L);
            Symbolic.CBNZ (Symbolic.X13, fieldDone);
          ]
      | _ -> []
    in
    [
      Symbolic.LDR (Symbolic.X12, baseReg, int16 fieldOffset);
      Symbolic.CBZ (Symbolic.X12, fieldDone);
    ]
    @ taggedGuard
    @ [
        Symbolic.CMP_reg (Symbolic.X12, Symbolic.X27);
        Symbolic.B_cond_label (Symbolic.LT, fieldDone);
        Symbolic.CMP_reg (Symbolic.X12, Symbolic.X28);
        Symbolic.B_cond_label (Symbolic.GT, fieldDone);
        Symbolic.LDR (Symbolic.X14, Symbolic.X12, 0);
      ]
    @ ARM64Operands.loadImmediate Symbolic.X15 Int64.max_int
    @ [
        Symbolic.CMP_reg (Symbolic.X14, Symbolic.X15);
        Symbolic.B_cond_label (Symbolic.EQ, fieldDone);
      ]
    @ refcountUpdate
    @ [ Symbolic.Label fieldDone ]
  in
  let releasePlanManagedRootFieldFrom (baseReg : Symbolic.reg)
      (fieldOffset : int) (path : string) (helperLabel : string) :
      Symbolic.instr list =
    let fieldDone =
      label (Printf.sprintf "leaf_plan_root_%s_%d_done" path fieldOffset)
    in
    [
      Symbolic.LDR (Symbolic.X12, baseReg, int16 fieldOffset);
      Symbolic.CBZ (Symbolic.X12, fieldDone);
      Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -112);
      Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
      Symbolic.STR (Symbolic.X30, Symbolic.SP, 96);
      Symbolic.MOV_reg (Symbolic.X0, Symbolic.X12);
      Symbolic.BL helperLabel;
      Symbolic.LDR (Symbolic.X30, Symbolic.SP, 96);
      Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
      Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 112);
      Symbolic.Label fieldDone;
    ]
  in
  let rec releasePlanFieldFrom (baseReg : Symbolic.reg) (fieldOffset : int)
      (path : string) (fieldReleasePlan : MemoryModel.rcReleasePlan) :
      Symbolic.instr list =
    match fieldReleasePlan with
    | MemoryModel.DynamicBufferRelease operation ->
        releasePlanDynamicBufferFieldFrom baseReg fieldOffset path operation
    | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
        releasePlanManagedRootFieldFrom baseReg fieldOffset path
          (leafListHelperLabelForReleasePlan fieldReleasePlan)
    | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
        releasePlanManagedRootFieldFrom baseReg fieldOffset path
          (leafDictHelperLabelForReleasePlan fieldReleasePlan)
    | MemoryModel.RootRelease (_, MemoryModel.ClosureHeap, _) ->
        releasePlanManagedRootFieldFrom baseReg fieldOffset path
          closureRefCountDecHelperLabel
    | MemoryModel.RootRelease (_, MemoryModel.StreamHeap, _) ->
        releasePlanManagedRootFieldFrom baseReg fieldOffset path
          streamRefCountDecHelperLabel
    | MemoryModel.RootRelease
        ( payloadSize,
          MemoryModel.GenericHeap,
          MemoryModel.FixedBlockPayloadRelease _ )
    | MemoryModel.RootRelease
        ( payloadSize,
          MemoryModel.GenericHeap,
          MemoryModel.BoxedSumPayloadRelease _ ) ->
        releasePlanGenericFieldFrom baseReg fieldOffset payloadSize path
          fieldReleasePlan
    | MemoryModel.RecursiveRelease sourceType ->
        releasePlanManagedRootFieldFrom baseReg fieldOffset path
          (recursiveNominalRefCountDecHelperLabel sourceType)
    | _ -> []
  and releasePlanBoxedSumVariantFieldsFrom (baseReg : Symbolic.reg)
      (path : string) (variants : MemoryModel.rcBoxedSumVariantRelease list) :
      Symbolic.instr list =
    let releaseVariant (variant : MemoryModel.rcBoxedSumVariantRelease) :
        (int * Symbolic.instr list) option =
      let releaseInstrs =
        variant.MemoryModel.fieldReleases
        |> List.concat_map
             (fun (MemoryModel.FieldRelease (fieldOffset, fieldReleasePlan)) ->
               releasePlanFieldFrom baseReg fieldOffset
                 (Printf.sprintf "%s_tag_%d" path variant.MemoryModel.tag)
                 fieldReleasePlan)
      in
      if isEmpty releaseInstrs then None
      else Some (variant.MemoryModel.tag, releaseInstrs)
    in
    let cases = variants |> List.filter_map releaseVariant in
    if isEmpty cases then []
    else
      let sumDone = label (Printf.sprintf "leaf_plan_sum_%s_done" path) in
      [ Symbolic.LDR (Symbolic.X10, baseReg, 0) ]
      @ (cases
        |> List.mapi (fun index (tag, releaseInstrs) ->
            let nextCase =
              label
                (Printf.sprintf "leaf_plan_sum_%s_variant_%d_next" path index)
            in
            [
              Symbolic.CMP_imm (Symbolic.X10, uint16 tag);
              Symbolic.B_cond_label (Symbolic.NE, nextCase);
            ]
            @ releaseInstrs
            @ [ Symbolic.B_label sumDone; Symbolic.Label nextCase ])
        |> List.concat)
      @ [ Symbolic.Label sumDone ]
  and releasePlanGenericFieldFrom (baseReg : Symbolic.reg) (fieldOffset : int)
      (payloadSize : int) (path : string)
      (fieldReleasePlan : MemoryModel.rcReleasePlan) : Symbolic.instr list =
    let fieldDone =
      label (Printf.sprintf "leaf_plan_generic_%s_%d_done" path fieldOffset)
    in
    let childFieldReleases =
      match fieldReleasePlan with
      | MemoryModel.RootRelease
          ( _,
            MemoryModel.GenericHeap,
            MemoryModel.FixedBlockPayloadRelease (_, fieldReleases) ) ->
          fieldReleases
          |> List.concat_map
               (fun
                 (MemoryModel.FieldRelease (childOffset, childReleasePlan)) ->
                 releasePlanFieldFrom Symbolic.X11 childOffset
                   (Printf.sprintf "%s_%d" path fieldOffset)
                   childReleasePlan)
      | MemoryModel.RootRelease
          ( _,
            MemoryModel.GenericHeap,
            MemoryModel.BoxedSumPayloadRelease (_, _, variants) ) ->
          releasePlanBoxedSumVariantFieldsFrom Symbolic.X11
            (Printf.sprintf "%s_%d" path fieldOffset)
            variants
      | _ -> []
    in
    [
      Symbolic.LDR (Symbolic.X12, baseReg, int16 fieldOffset);
      Symbolic.CBZ (Symbolic.X12, fieldDone);
      Symbolic.LDR (Symbolic.X15, Symbolic.X12, int16 payloadSize);
      Symbolic.SUB_imm (Symbolic.X15, Symbolic.X15, 1);
      Symbolic.STR (Symbolic.X15, Symbolic.X12, int16 payloadSize);
      Symbolic.CBNZ (Symbolic.X15, fieldDone);
      (* X11 is the base of the enclosing fields when this field is nested *)
      Symbolic.STP_pre (Symbolic.X11, Symbolic.X30, Symbolic.SP, -16);
      Symbolic.MOV_reg (Symbolic.X11, Symbolic.X12);
    ]
    @ childFieldReleases
    @ [ Symbolic.MOV_reg (Symbolic.X12, Symbolic.X11) ]
    @ (if payloadSize >= 0 && payloadSize < freeListSize then
         freeListSlot Symbolic.X13 payloadSize
         @ [
             Symbolic.LDR (Symbolic.X14, Symbolic.X13, 0);
             Symbolic.STR (Symbolic.X14, Symbolic.X12, 0);
             Symbolic.STR (Symbolic.X12, Symbolic.X13, 0);
           ]
       else [])
    @ leakDec
    @ [
        Symbolic.LDP_post (Symbolic.X11, Symbolic.X30, Symbolic.SP, 16);
        Symbolic.Label fieldDone;
      ]
  in
  let releaseManagedLeafFieldsFromPlan (releasePlan : MemoryModel.rcReleasePlan)
      : Symbolic.instr list =
    match releasePlan with
    | MemoryModel.RootRelease
        ( _,
          MemoryModel.GenericHeap,
          MemoryModel.FixedBlockPayloadRelease (_, fieldReleases) ) ->
        fieldReleases
        |> List.concat_map
             (fun (MemoryModel.FieldRelease (fieldOffset, fieldReleasePlan)) ->
               releasePlanFieldFrom Symbolic.X8 fieldOffset "root"
                 fieldReleasePlan)
    | MemoryModel.RootRelease
        ( _,
          MemoryModel.GenericHeap,
          MemoryModel.BoxedSumPayloadRelease (_, _, variants) ) ->
        releasePlanBoxedSumVariantFieldsFrom Symbolic.X8 "root" variants
    | _ -> []
  in
  let releaseLeafPayload =
    match
      ( leafGenericPayloadSize,
        releaseLeafDynamicBufferPayload,
        releaseLeafListPayload,
        releaseLeafDictPayload,
        releaseLeafClosurePayload )
    with
    | None, false, false, false, false -> (
        match leafGenericReleasePlan with
        | Some (MemoryModel.RecursiveRelease sourceType) ->
            releaseRecursivePayload sourceType
        | Some
            (MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) as
             listReleasePlan) ->
            releasePlanManagedRootFieldFrom Symbolic.X3 0 "nested_list"
              (leafListHelperLabelForReleasePlan listReleasePlan)
        | Some
            (MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) as
             dictReleasePlan) ->
            releaseLeafDictPayloadWithHelper
              (leafDictHelperLabelForReleasePlan dictReleasePlan)
        | _ -> [])
    | None, true, _, _, _ -> releaseDynamicBufferPayload
    | None, false, true, _, _ ->
        [ Symbolic.LDR (Symbolic.X8, Symbolic.X3, 0) ]
        @ addChild "leaf_payload_list"
    | None, false, false, true, _ ->
        let helperLabel =
          if helperLabel = listRefCountDecDictListHelperLabel then
            dictRefCountDecListValueHelperLabel
          else dictRefCountDecHelperLabel
        in
        releaseLeafDictPayloadWithHelper helperLabel
    | None, false, false, false, true -> releaseClosurePayload
    | Some payloadSize, _, _, _, _ ->
        let releaseValue =
          match
            Option.bind leafGenericReleasePlan
              (collectionGenericDecHelper payloadSize)
          with
          | Some helperLabel ->
              ARM64EmitReferenceCounts.decrementCollectionPayload
                ~doneLabel:leafPayloadDone ~helperLabel ~addr:Symbolic.X8
                ~count:Symbolic.X9 payloadSize
          | None ->
              let releaseLeafFieldPayloads =
                Option.fold ~none:[] ~some:releaseManagedLeafFieldsFromPlan
                  leafGenericReleasePlan
              in
              [
                Symbolic.LDR (Symbolic.X9, Symbolic.X8, int16 payloadSize);
                Symbolic.SUB_imm (Symbolic.X9, Symbolic.X9, 1);
                Symbolic.STR (Symbolic.X9, Symbolic.X8, int16 payloadSize);
                Symbolic.CBNZ (Symbolic.X9, leafPayloadDone);
              ]
              @ releaseLeafFieldPayloads
              @ (if isEmpty releaseLeafFieldPayloads then []
                 else [ Symbolic.LDR (Symbolic.X8, Symbolic.X3, 0) ])
              @ (if payloadSize >= 0 && payloadSize < freeListSize then
                   [
                     Symbolic.LDR (Symbolic.X10, Symbolic.X27, int16 payloadSize);
                     Symbolic.STR (Symbolic.X10, Symbolic.X8, 0);
                     Symbolic.STR (Symbolic.X8, Symbolic.X27, int16 payloadSize);
                   ]
                 else [])
              @ leakDec
              @ [ Symbolic.Label leafPayloadDone ]
        in
        [
          Symbolic.LDR (Symbolic.X8, Symbolic.X3, 0);
          Symbolic.CBZ (Symbolic.X8, leafPayloadDone);
          Symbolic.AND_imm (Symbolic.X9, Symbolic.X8, 7L);
          Symbolic.CBNZ (Symbolic.X9, leafPayloadDone);
          Symbolic.CMP_reg (Symbolic.X8, Symbolic.X27);
          Symbolic.B_cond_label (Symbolic.LT, leafPayloadDone);
          Symbolic.CMP_reg (Symbolic.X8, Symbolic.X28);
          Symbolic.B_cond_label (Symbolic.GT, leafPayloadDone);
        ]
        @ releaseValue
  in
  let preserveForPayloadRelease instructions =
    if isEmpty releaseLeafPayload then [] else instructions
  in
  let { ARM64EmitReferenceCounts.node; size; save; restore; _ } =
    ARM64EmitReferenceCounts.collectionTraversal releaseLeafPayload
  in
  (* The trailing count offset also selects the free list. When there is
     no payload traversal, load structural edges before recycling the node
     and use that offset directly in both accesses to the free-list head. *)
  let recycle offset next =
    let open Symbolic in
    [ LDR (X13, X27, offset); STR (X13, node, 0); STR (node, X27, offset) ]
    @ leakDec @ [ B_label next ]
  in
  let destroy kind offset =
    let open Symbolic in
    let collect target = [ MOVZ (size, offset, 0); B_label target ] in
    match kind with
    | `Digit -> LDP (X0, X8, node, 16) :: recycle offset visitPair
    | `Branch when isEmpty releaseLeafPayload ->
        LDP (X0, X8, node, 8) :: recycle offset visitPair
    | (`Leaf | `VectorLeaf) when isEmpty releaseLeafPayload ->
        recycle offset popOrRet
    | `Vector -> LDR (X0, node, 16) :: recycle offset loopCheck
    | `VectorNode -> collect collectVNode
    | `Leaf | `Branch -> collect collectTree
    | `VectorLeaf -> collect collectLeaf
  in
  [ Symbolic.Label helperLabel ]
  @ save
  @ preserveForPayloadRelease
      [
        Symbolic.STP_pre (Symbolic.X19, Symbolic.X20, Symbolic.SP, -32);
        Symbolic.STR (Symbolic.X21, Symbolic.SP, 16);
      ]
  @ [
      Symbolic.MOVZ (Symbolic.X1, 0, 0);
      Symbolic.CBZ (Symbolic.X0, popOrRet);
      Symbolic.Label loopCheck;
      Symbolic.AND_imm (node, Symbolic.X0, 0xFFFFFFFFFFFFFFF8L);
      Symbolic.CMP_reg (node, Symbolic.X27);
      Symbolic.B_cond_label (Symbolic.LT, popOrRet);
      Symbolic.CMP_reg (node, Symbolic.X28);
      Symbolic.B_cond_label (Symbolic.GT, popOrRet);
    ]
  @ dispatchNode label Symbolic.X0 invalidTag (fun kind offset ->
      ARM64EmitReferenceCounts.decrementCount ~doneLabel:popOrRet ~addr:node
        ~count:Symbolic.X13 offset
      @ destroy kind offset)
  (* Keep short bit-test branches local even with a large payload destructor. *)
  @ [ Symbolic.Label invalidTag; Symbolic.B_label popOrRet ]
  (* A digit always has a tree and a branch always has a left child.
     Only a digit can have an empty second edge. *)
  @ [ Symbolic.Label visitPair; Symbolic.CBZ (Symbolic.X8, loopCheck) ]
  @ ARM64EmitReferenceCounts.pushChild Symbolic.X8
  @ [
      Symbolic.B_label loopCheck;
      (* vector inner node: count at 0, children from 8 *)
      Symbolic.Label collectVNode;
      Symbolic.MOVZ (Symbolic.X0, 0, 0);
      Symbolic.LDR (Symbolic.X11, node, 0);
      Symbolic.ADD_imm (Symbolic.X12, node, 8);
      Symbolic.Label vnodeLoop;
      Symbolic.CBZ (Symbolic.X11, vnodeDone);
      Symbolic.LDR (Symbolic.X8, Symbolic.X12, 0);
    ]
  @ addChild "vnode_child"
  @ [
      Symbolic.ADD_imm (Symbolic.X12, Symbolic.X12, 8);
      Symbolic.SUB_imm (Symbolic.X11, Symbolic.X11, 1);
      Symbolic.B_label vnodeLoop;
      Symbolic.Label vnodeDone;
      Symbolic.B_label freeNode;
    ]
  (* Only managed payloads need a traversal of leaf values. The dead
     vector leaf count word holds the next index across payload calls. *)
  @ (if isEmpty releaseLeafPayload then []
     else
       [
         Symbolic.Label collectLeaf;
         Symbolic.MOVZ (Symbolic.X0, 0, 0);
         Symbolic.MOV_reg (Symbolic.X20, node);
         Symbolic.Label vleafNext;
         Symbolic.LDR (Symbolic.X9, Symbolic.X20, 264);
         Symbolic.LDR (Symbolic.X10, Symbolic.X20, 0);
         Symbolic.CMP_reg (Symbolic.X9, Symbolic.X10);
         Symbolic.B_cond_label (Symbolic.GE, vleafDone);
         Symbolic.CBZ (Symbolic.X0, vleafElement);
       ]
       @ ARM64EmitReferenceCounts.pushChild Symbolic.X0
       @ [
           Symbolic.MOVZ (Symbolic.X0, 0, 0);
           Symbolic.Label vleafElement;
           Symbolic.MOVZ (Symbolic.X19, 6, 0);
           Symbolic.MOVZ (Symbolic.X21, 264, 0);
           Symbolic.ADD_shifted (node, Symbolic.X20, Symbolic.X9, 3);
           Symbolic.ADD_imm (node, node, 8);
           Symbolic.B_label releasePayloadAt;
           Symbolic.Label vleafAfter;
           Symbolic.LDR (Symbolic.X9, node, 264);
           Symbolic.ADD_imm (Symbolic.X9, Symbolic.X9, 1);
           Symbolic.STR (Symbolic.X9, node, 264);
           Symbolic.B_label vleafNext;
           Symbolic.Label vleafDone;
           Symbolic.MOV_reg (node, Symbolic.X20);
           Symbolic.MOVZ (size, 264, 0);
           Symbolic.B_label freeNode;
           Symbolic.Label collectTree;
           Symbolic.AND_imm (Symbolic.X19, Symbolic.X0, 7L);
           Symbolic.MOVZ (Symbolic.X0, 0, 0);
           Symbolic.MOV_reg (Symbolic.X20, node);
           Symbolic.MOV_reg (Symbolic.X21, size);
           Symbolic.Label releasePayloadAt;
         ]
       @ releaseLeafPayload
       @ [
           Symbolic.MOV_reg (node, Symbolic.X20);
           Symbolic.MOV_reg (size, Symbolic.X21);
           Symbolic.CMP_imm (Symbolic.X19, 6);
           Symbolic.B_cond_label (Symbolic.EQ, vleafAfter);
           Symbolic.CMP_imm (Symbolic.X19, 3);
           Symbolic.B_cond_label (Symbolic.NE, freeNode);
           Symbolic.LDR (Symbolic.X8, node, 8);
         ]
       @ addChild "node_left"
       @ [ Symbolic.LDR (Symbolic.X8, node, 16) ]
       @ addChild "node_right")
  @ [
      Symbolic.Label freeNode;
      Symbolic.ADD_reg (Symbolic.X12, Symbolic.X27, size);
      Symbolic.LDR (Symbolic.X13, Symbolic.X12, 0);
      Symbolic.STR (Symbolic.X13, node, 0);
      Symbolic.STR (node, Symbolic.X12, 0);
    ]
  @ leakDec
  @ [
      (* Only nonempty children are pushed. A missing first child can
         fall through directly to the pending stack. *)
      Symbolic.CBNZ (Symbolic.X0, loopCheck);
      Symbolic.Label popOrRet;
      Symbolic.CBZ (Symbolic.X1, helperRet);
      ARM64EmitReferenceCounts.popChild;
      Symbolic.B_label loopCheck;
      Symbolic.Label helperRet;
    ]
  @ preserveForPayloadRelease
      [
        Symbolic.LDR (Symbolic.X21, Symbolic.SP, 16);
        Symbolic.LDP_post (Symbolic.X19, Symbolic.X20, Symbolic.SP, 32);
      ]
  @ restore @ [ Symbolic.RET ]

type listRefCountDecHelperSpec = {
  label : string;
  releaseLeafListPayload : bool;
  releaseLeafDictPayload : bool;
  releaseLeafClosurePayload : bool;
}

let listRefCountDecHelperSpecs : listRefCountDecHelperSpec list =
  [
    {
      label = listRefCountDecHelperLabel;
      releaseLeafListPayload = false;
      releaseLeafDictPayload = false;
      releaseLeafClosurePayload = false;
    };
    {
      label = listRefCountDecListHelperLabel;
      releaseLeafListPayload = true;
      releaseLeafDictPayload = false;
      releaseLeafClosurePayload = false;
    };
    {
      label = listRefCountDecDictHelperLabel;
      releaseLeafListPayload = false;
      releaseLeafDictPayload = true;
      releaseLeafClosurePayload = false;
    };
    {
      label = listRefCountDecDictListHelperLabel;
      releaseLeafListPayload = false;
      releaseLeafDictPayload = true;
      releaseLeafClosurePayload = false;
    };
    {
      label = listRefCountDecClosureHelperLabel;
      releaseLeafListPayload = false;
      releaseLeafDictPayload = false;
      releaseLeafClosurePayload = true;
    };
  ]

let generateNeededListRefCountDecHelpers (ctx : codeGenContext)
    (neededHelperLabels : StringOrder.Set.t)
    (plannedListDecHelpers :
      (int * MemoryModel.rcReleasePlan) StringOrder.Map.t) : Symbolic.instr list
    =
  let staticHelpers =
    (listRefCountDecHelperSpecs
    |> List.concat_map (fun spec ->
        if StringOrder.Set.mem spec.label neededHelperLabels then
          generateListRefCountDecHelperWith spec.label ctx None None false
            spec.releaseLeafListPayload spec.releaseLeafDictPayload
            spec.releaseLeafClosurePayload
        else []))
    @ (if
         StringOrder.Set.mem listRefCountDecStringHelperLabel neededHelperLabels
       then
         generateListRefCountDecHelperWith listRefCountDecStringHelperLabel ctx
           None None true false false false
       else [])
    @
    if StringOrder.Set.mem listRefCountDecBlobHelperLabel neededHelperLabels
    then
      generateListRefCountDecHelperWith listRefCountDecBlobHelperLabel ctx None
        None true false false false
    else []
  in
  let plannedHelpers =
    plannedListDecHelpers |> StringOrder.Map.bindings
    |> List.concat_map (fun (helperLabel, (payloadSize, releasePlan)) ->
        if StringOrder.Set.mem helperLabel neededHelperLabels then
          let plannedPayloadSize =
            match releasePlan with
            | MemoryModel.RecursiveRelease _
            | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
                None
            | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) -> None
            | _ -> Some payloadSize
          in
          generateListRefCountDecHelperWith helperLabel ctx plannedPayloadSize
            (Some releasePlan) false false false false
        else [])
  in
  staticHelpers @ plannedHelpers
