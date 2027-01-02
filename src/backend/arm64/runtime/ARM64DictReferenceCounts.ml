(*
   ARM64DictReferenceCounts.ml - Generate HAMT root and recursive payload lifetime helpers.
*)
[@@@warning "-4"]

open! MemoryModel

let isEmpty xs = xs = []

let int16 value =
  let low = value land 65535 in
  if low >= 32768 then low - 65536 else low

let uint16 value = value land 65535

module F = StructuralFormat

let number n = F.Scalar (string_of_int n)

let kindValue kind =
  F.Union
    ( (match kind with
      | MemoryModel.GenericHeap -> "GenericHeap"
      | StreamHeap -> "StreamHeap"
      | TaggedList -> "TaggedList"
      | DictHeap -> "DictHeap"
      | ClosureHeap -> "ClosureHeap"),
      [] )

let operationValue = function
  | MemoryModel.FixedSizeRoot (size, kind) ->
      F.Union ("FixedSizeRoot", [ number size; kindValue kind ])
  | DynamicStringBuffer -> F.Union ("DynamicStringBuffer", [])
  | DynamicBlobBuffer -> F.Union ("DynamicBlobBuffer", [])
  | DynamicIntBuffer -> F.Union ("DynamicIntBuffer", [])

let rec planValue = function
  | MemoryModel.NoReleasePlan -> F.Union ("NoReleasePlan", [])
  | DynamicBufferRelease operation ->
      F.Union ("DynamicBufferRelease", [ operationValue operation ])
  | RecursiveRelease typ -> F.Union ("RecursiveRelease", [ F.semanticValue typ ])
  | RootRelease (size, kind, payload) ->
      F.Union
        ("RootRelease", [ number size; kindValue kind; payloadValue payload ])

and fieldValue (MemoryModel.FieldRelease (offset, plan)) =
  F.Union ("FieldRelease", [ number offset; planValue plan ])

and fieldsValue fields = F.Sequence (List.map fieldValue fields)

and payloadValue = function
  | MemoryModel.NoPayloadRelease -> F.Union ("NoPayloadRelease", [])
  | FixedBlockPayloadRelease (size, fields) ->
      F.Union ("FixedBlockPayloadRelease", [ number size; fieldsValue fields ])
  | BoxedSumPayloadRelease (size, fields, variants) ->
      F.Union
        ( "BoxedSumPayloadRelease",
          [
            number size;
            fieldsValue fields;
            F.Sequence
              (List.map
                 (fun (variant : MemoryModel.rcBoxedSumVariantRelease) ->
                   F.Record
                     [
                       ("Tag", number variant.MemoryModel.tag);
                       ( "FieldReleases",
                         fieldsValue variant.MemoryModel.fieldReleases );
                     ])
                 variants);
          ] )
  | TaggedListPayloadRelease plan ->
      F.Union ("TaggedListPayloadRelease", [ planValue plan ])
  | DictPayloadRelease (key, value) ->
      F.Union ("DictPayloadRelease", [ planValue key; planValue value ])
  | ClosurePayloadRelease fields ->
      F.Union ("ClosurePayloadRelease", [ fieldsValue fields ])

let planText value = F.format (planValue value)

open ARM64CodeGenTypes
open HeapAllocation
open ARM64ReleaseSelection

(* Dispatch directly on the two tag bits of a validated address. Both bit
   tests have short reach, so keep their targets here even when a nested
   release plan generates a large helper. Tag 2 falls through to the leaf. *)
let dispatchRoot label root ~empty ~internal ~collision =
  let open Symbolic in
  let even = label "even" in
  let branch = label "branch" in
  let leaf = label "leaf" in
  [
    TBZ_label (root, 0, even);
    TBZ_label (root, 1, branch);
    B_label collision;
    Label branch;
    B_label internal;
    Label even;
    TBNZ_label (root, 1, leaf);
    B_label empty;
    Label leaf;
  ]

(*
   X9 = tagged HAMT root. Tags: 1 internal, 2 leaf, 3 collision.
   Clobber only reserved integer and SIMD scratch registers.
   D16 is reserved scratch: count the bitmap bytes, horizontally add
   them, and zero-extend the resulting byte into the child count.
*)
let generateDictRefCountIncHelper () : Symbolic.instr list =
  let label (name : string) : string =
    Printf.sprintf "__dark_dict_rc_inc_%s" name
  in
  let internalTag = label "internal" in
  let collisionTag = label "collision" in
  let haveAddress = label "have_address" in
  let helperRet = label "ret" in
  let incrementAt address offset =
    [
      Symbolic.LDR (Symbolic.X14, address, offset);
      Symbolic.ADD_imm (Symbolic.X14, Symbolic.X14, 1);
      Symbolic.STR (Symbolic.X14, address, offset);
      Symbolic.RET;
    ]
  in
  [
    Symbolic.Label dictRefCountIncHelperLabel;
    Symbolic.AND_imm (Symbolic.X11, Symbolic.X9, 0xFFFFFFFFFFFFFFF8L);
    Symbolic.CMP_reg (Symbolic.X11, Symbolic.X27);
    Symbolic.B_cond_label (Symbolic.LT, helperRet);
    Symbolic.CMP_reg (Symbolic.X11, Symbolic.X28);
    Symbolic.B_cond_label (Symbolic.GE, helperRet);
  ]
  @ dispatchRoot label Symbolic.X9 ~empty:helperRet ~internal:internalTag
      ~collision:collisionTag
  @ incrementAt Symbolic.X11 16
  @ [
      Symbolic.Label collisionTag;
      Symbolic.LDR (Symbolic.X12, Symbolic.X11, 0);
      Symbolic.ADD_shifted (Symbolic.X13, Symbolic.X11, Symbolic.X12, 4);
      Symbolic.B_label haveAddress;
      Symbolic.Label internalTag;
      Symbolic.LDR (Symbolic.X13, Symbolic.X11, 0);
    ]
  @ ARM64EmitInteger.popCount64 Symbolic.X12 Symbolic.X13
  @ [
      Symbolic.ADD_shifted (Symbolic.X13, Symbolic.X11, Symbolic.X12, 3);
      Symbolic.Label haveAddress;
    ]
  @ incrementAt Symbolic.X13 8
  @ [ Symbolic.Label helperRet; Symbolic.RET ]

(*
   This contiguous all-ones mask is an encodable AArch64 logical immediate.
   X0 = current tagged HAMT root, X1 = pending work stack count.
   bitmap
   D16 is reserved scratch: count the bitmap bytes, horizontally add
   them, and zero-extend the resulting byte into the child count.
   Internal nodes select their first child before reaching freeNode.
   The traversal checks each selected node's tag and heap address before
   reading its header or refcount.
   Leaves and collisions have no child, so clear the released root.
*)
let generateDictRefCountDecHelper (helperLabel : string)
    (keyReleasePlan : MemoryModel.rcReleasePlan)
    (releaseLeafDynamicValue : bool) (releaseLeafListValue : bool)
    (releaseLeafDictValueHelper : string option)
    (releaseLeafClosureValue : bool) (releaseLeafStreamValue : bool)
    (leafFixedBlockValueRelease : (int * MemoryModel.rcReleasePlan) option)
    (releaseLeafTupleStringListValue : bool)
    (releaseLeafTupleStringListDictValue : bool)
    (releaseLeafSumStringValue : bool) (ctx : codeGenContext) :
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
  let loopCheck = label "loop_check" in
  let popOrRet = label "pop_or_ret" in
  let helperRet = label "ret" in
  let internalTag = label "internal" in
  let collisionTag = label "collision" in
  let collectLoop = label "collect_loop" in
  let pushChild = label "push_child" in
  let nextChild = label "next_child" in
  let freeNode = label "free_node" in
  let skipFreeList = label "skip_freelist" in
  let tupleStringListValueDone = label "tuple_string_list_value_done" in
  let tupleStringBufferDone = label "tuple_string_buffer_done" in
  let sumStringValueDone = label "sum_string_value_done" in
  let sumStringBufferDone = label "sum_string_buffer_done" in
  let releaseManagedRootValueAtBaseInstrs (baseReg : Symbolic.reg)
      (fieldOffset : int) (targetHelperLabel : string) =
    [
      Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -112);
      Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
      Symbolic.STR (Symbolic.X30, Symbolic.SP, 96);
      Symbolic.LDR (Symbolic.X0, baseReg, fieldOffset);
      Symbolic.BL targetHelperLabel;
      Symbolic.LDR (Symbolic.X30, Symbolic.SP, 96);
      Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
      Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 112);
    ]
  in
  let releaseDynamicBufferFieldAtBaseInstrs (baseReg : Symbolic.reg)
      (fieldOffset : int) (operation : MemoryModel.rcOperation)
      (skipLabel : string) : Symbolic.instr list =
    let refcountUpdate = releaseBufferCount Symbolic.X12 Symbolic.X15 leakDec in
    let taggedGuard =
      match operation with
      | MemoryModel.DynamicIntBuffer ->
          [
            Symbolic.AND_imm (Symbolic.X13, Symbolic.X12, 1L);
            Symbolic.CBNZ (Symbolic.X13, skipLabel);
          ]
      | _ -> []
    in
    [
      Symbolic.LDR (Symbolic.X12, baseReg, fieldOffset);
      Symbolic.CBZ (Symbolic.X12, skipLabel);
    ]
    @ taggedGuard
    @ [
        Symbolic.CMP_reg (Symbolic.X12, Symbolic.X27);
        Symbolic.B_cond_label (Symbolic.LT, skipLabel);
        Symbolic.CMP_reg (Symbolic.X12, Symbolic.X28);
        Symbolic.B_cond_label (Symbolic.GT, skipLabel);
        Symbolic.LDR (Symbolic.X15, Symbolic.X12, 0);
      ]
    @ ARM64Operands.loadImmediate Symbolic.X13 Int64.max_int
    @ [
        Symbolic.CMP_reg (Symbolic.X15, Symbolic.X13);
        Symbolic.B_cond_label (Symbolic.EQ, skipLabel);
      ]
    @ refcountUpdate
    @ [ Symbolic.Label skipLabel ]
  in
  let rec releasePlanFieldFrom (baseReg : Symbolic.reg) (fieldOffset : int)
      (path : string) (fieldReleasePlan : MemoryModel.rcReleasePlan) :
      Symbolic.instr list =
    match fieldReleasePlan with
    | MemoryModel.DynamicBufferRelease operation ->
        releaseDynamicBufferFieldAtBaseInstrs baseReg (int16 fieldOffset)
          operation
          (label (Printf.sprintf "generic_dynamic_%s_%d_done" path fieldOffset))
    | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
        releaseManagedRootValueAtBaseInstrs baseReg (int16 fieldOffset)
          (listDecHelperForReleasePlan fieldReleasePlan)
    | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
        releaseManagedRootValueAtBaseInstrs baseReg (int16 fieldOffset)
          (dictDecHelperForReleasePlan fieldReleasePlan)
    | MemoryModel.RootRelease (_, MemoryModel.ClosureHeap, _) ->
        releaseManagedRootValueAtBaseInstrs baseReg (int16 fieldOffset)
          closureRefCountDecHelperLabel
    | MemoryModel.RecursiveRelease sourceType ->
        releaseManagedRootValueAtBaseInstrs baseReg (int16 fieldOffset)
          (recursiveNominalRefCountDecHelperLabel sourceType)
    | MemoryModel.RootRelease
        ( payloadSize,
          MemoryModel.GenericHeap,
          MemoryModel.FixedBlockPayloadRelease _ )
    | MemoryModel.RootRelease
        ( payloadSize,
          MemoryModel.GenericHeap,
          MemoryModel.BoxedSumPayloadRelease _ ) ->
        releaseGenericValueAtBaseInstrs baseReg (int16 fieldOffset) payloadSize
          fieldReleasePlan
          (Printf.sprintf "%s_%d" path fieldOffset)
    | _ -> []
  and releasePlanBoxedSumVariantFieldsFrom (baseReg : Symbolic.reg)
      (path : string) (variants : MemoryModel.rcBoxedSumVariantRelease list) :
      Symbolic.instr list =
    let releaseVariant (variant : MemoryModel.rcBoxedSumVariantRelease) =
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
      let sumDone = label (Printf.sprintf "generic_sum_%s_done" path) in
      [ Symbolic.LDR (Symbolic.X10, baseReg, 0) ]
      @ (cases
        |> List.mapi (fun index (tag, releaseInstrs) ->
            let nextCase =
              label (Printf.sprintf "generic_sum_%s_variant_%d_next" path index)
            in
            [
              Symbolic.CMP_imm (Symbolic.X10, uint16 tag);
              Symbolic.B_cond_label (Symbolic.NE, nextCase);
            ]
            @ releaseInstrs
            @ [ Symbolic.B_label sumDone; Symbolic.Label nextCase ])
        |> List.concat)
      @ [ Symbolic.Label sumDone ]
  and releaseGenericValueAtBaseInstrs (baseReg : Symbolic.reg)
      (fieldOffset : int) (payloadSize : int)
      (releasePlan : MemoryModel.rcReleasePlan) (path : string) :
      Symbolic.instr list =
    let genericDone = label (Printf.sprintf "generic_value_%s_done" path) in
    let childFieldReleases =
      match releasePlan with
      | MemoryModel.RootRelease
          ( _,
            MemoryModel.GenericHeap,
            MemoryModel.FixedBlockPayloadRelease (_, fieldReleases) ) ->
          fieldReleases
          |> List.concat_map
               (fun
                 (MemoryModel.FieldRelease (childOffset, childReleasePlan)) ->
                 releasePlanFieldFrom Symbolic.X11 childOffset
                   (Printf.sprintf "%s_%d" path childOffset)
                   childReleasePlan)
      | MemoryModel.RootRelease
          ( _,
            MemoryModel.GenericHeap,
            MemoryModel.BoxedSumPayloadRelease (_, _, variants) ) ->
          releasePlanBoxedSumVariantFieldsFrom Symbolic.X11 path variants
      | _ -> []
    in
    [
      Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -112);
      Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
      Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
      Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
      Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
      Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
      Symbolic.STR (Symbolic.X30, Symbolic.SP, 96);
      Symbolic.LDR (Symbolic.X12, baseReg, fieldOffset);
      Symbolic.CBZ (Symbolic.X12, genericDone);
      Symbolic.LDR (Symbolic.X15, Symbolic.X12, int16 payloadSize);
      Symbolic.SUB_imm (Symbolic.X15, Symbolic.X15, 1);
      Symbolic.STR (Symbolic.X15, Symbolic.X12, int16 payloadSize);
      Symbolic.CBNZ (Symbolic.X15, genericDone);
      Symbolic.MOV_reg (Symbolic.X11, Symbolic.X12);
      Symbolic.STR (Symbolic.X12, Symbolic.SP, 104);
    ]
    @ childFieldReleases
    @ [ Symbolic.LDR (Symbolic.X12, Symbolic.SP, 104) ]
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
        Symbolic.Label genericDone;
        Symbolic.LDR (Symbolic.X30, Symbolic.SP, 96);
        Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
        Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
        Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
        Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
        Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
        Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 112);
      ]
  in
  let releaseCollectionValue baseReg offset payloadSize plan path =
    match collectionGenericDecHelper payloadSize plan with
    | None ->
        releaseGenericValueAtBaseInstrs baseReg offset payloadSize plan path
    | Some helperLabel ->
        let doneLabel = label (path ^ "_outlined_done") in
        [
          Symbolic.LDR (Symbolic.X12, baseReg, offset);
          Symbolic.CBZ (Symbolic.X12, doneLabel);
        ]
        @ ARM64EmitReferenceCounts.decrementCollectionPayload ~doneLabel
            ~helperLabel ~addr:Symbolic.X12 ~count:Symbolic.X15 payloadSize
  in
  (* Tag dispatch has already distinguished a single key/value pair from a
     collision array. Both layouts use the same offsets within a pair. *)
  let releaseDynamicValue base path =
    if releaseLeafDynamicValue then
      releaseDynamicBufferFieldAtBaseInstrs base 8
        MemoryModel.DynamicStringBuffer
        (label (path ^ "_dynamic_done"))
    else []
  in
  let releaseManagedValue base path =
    let call = releaseManagedRootValueAtBaseInstrs base 8 in
    (if releaseLeafListValue then call listRefCountDecHelperLabel else [])
    @ Option.fold ~none:[] ~some:call releaseLeafDictValueHelper
    @ (if releaseLeafClosureValue then call closureRefCountDecHelperLabel
       else [])
    @ (if releaseLeafStreamValue then call streamRefCountDecHelperLabel else [])
    @
    match leafFixedBlockValueRelease with
    | Some (_, MemoryModel.RecursiveRelease sourceType) ->
        call (recursiveNominalRefCountDecHelperLabel sourceType)
    | Some (payloadSize, plan) ->
        releaseCollectionValue base 8 payloadSize plan path
    | None -> []
  in
  (* X5 and X6 survive nested releases. Recompute the entry address in X11
     for each iteration since the field destructor can use it as scratch. *)
  let collisionLoop path release =
    if isEmpty release then []
    else
      let next = label (path ^ "_loop") in
      let doneLabel = label (path ^ "_done") in
      let open Symbolic in
      [
        LDR (X5, X3, 0);
        MOVZ (X6, 0, 0);
        Label next;
        CMP_reg (X6, X5);
        B_cond_label (GE, doneLabel);
        ADD_shifted (X11, X3, X6, 4);
        ADD_imm (X11, X11, 8);
      ]
      @ release
      @ [ ADD_imm (X6, X6, 1); B_label next; Label doneLabel ]
  in
  let releaseLeafTupleStringListValueInstrs =
    if releaseLeafTupleStringListValue || releaseLeafTupleStringListDictValue
    then
      let tupleRefcountOffset =
        if releaseLeafTupleStringListDictValue then 24 else 16
      in
      let tuplePayloadSize =
        if releaseLeafTupleStringListDictValue then 24 else 16
      in
      let bufferLeakDec = leakDec in
      let bufferRefcountUpdate =
        releaseBufferCount Symbolic.X12 Symbolic.X15 bufferLeakDec
      in
      let tupleLeakDec = leakDec in
      [
        Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -112);
        Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
        Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
        Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
        Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
        Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
        Symbolic.STR (Symbolic.X30, Symbolic.SP, 96);
        Symbolic.LDR (Symbolic.X11, Symbolic.X3, 8);
        Symbolic.STR (Symbolic.X11, Symbolic.SP, 104);
        Symbolic.CBZ (Symbolic.X11, tupleStringListValueDone);
        Symbolic.LDR (Symbolic.X12, Symbolic.X11, tupleRefcountOffset);
        Symbolic.SUB_imm (Symbolic.X12, Symbolic.X12, 1);
        Symbolic.STR (Symbolic.X12, Symbolic.X11, tupleRefcountOffset);
        Symbolic.CBNZ (Symbolic.X12, tupleStringListValueDone);
        Symbolic.LDR (Symbolic.X12, Symbolic.X11, 0);
        Symbolic.CBZ (Symbolic.X12, tupleStringBufferDone);
        Symbolic.LDR (Symbolic.X15, Symbolic.X12, 0);
      ]
      @ ARM64Operands.loadImmediate Symbolic.X13 Int64.max_int
      @ [
          Symbolic.CMP_reg (Symbolic.X15, Symbolic.X13);
          Symbolic.B_cond_label (Symbolic.EQ, tupleStringBufferDone);
        ]
      @ bufferRefcountUpdate
      @ [
          Symbolic.Label tupleStringBufferDone;
          Symbolic.LDR (Symbolic.X11, Symbolic.SP, 104);
          Symbolic.LDR (Symbolic.X0, Symbolic.X11, 8);
          Symbolic.BL listRefCountDecHelperLabel;
        ]
      @ (if releaseLeafTupleStringListDictValue then
           [
             Symbolic.LDR (Symbolic.X11, Symbolic.SP, 104);
             Symbolic.LDR (Symbolic.X0, Symbolic.X11, 16);
             Symbolic.BL dictRefCountDecHelperLabel;
           ]
         else [])
      @ [
          Symbolic.LDR (Symbolic.X11, Symbolic.SP, 104);
          Symbolic.ADD_imm (Symbolic.X13, Symbolic.X27, tuplePayloadSize);
          Symbolic.LDR (Symbolic.X14, Symbolic.X13, 0);
          Symbolic.STR (Symbolic.X14, Symbolic.X11, 0);
          Symbolic.STR (Symbolic.X11, Symbolic.X13, 0);
        ]
      @ tupleLeakDec
      @ [
          Symbolic.Label tupleStringListValueDone;
          Symbolic.LDR (Symbolic.X30, Symbolic.SP, 96);
          Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
          Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
          Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
          Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
          Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
          Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 112);
        ]
    else []
  in
  let releaseLeafSumStringValueInstrs =
    if releaseLeafSumStringValue then
      let bufferLeakDec = leakDec in
      let bufferRefcountUpdate =
        releaseBufferCount Symbolic.X12 Symbolic.X15 bufferLeakDec
      in
      [
        Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -112);
        Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
        Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
        Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
        Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
        Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
        Symbolic.STR (Symbolic.X30, Symbolic.SP, 96);
        Symbolic.LDR (Symbolic.X11, Symbolic.X3, 8);
        Symbolic.CBZ (Symbolic.X11, sumStringValueDone);
        Symbolic.LDR (Symbolic.X12, Symbolic.X11, 16);
        Symbolic.SUB_imm (Symbolic.X12, Symbolic.X12, 1);
        Symbolic.STR (Symbolic.X12, Symbolic.X11, 16);
        Symbolic.CBNZ (Symbolic.X12, sumStringValueDone);
        Symbolic.LDR (Symbolic.X12, Symbolic.X11, 8);
        Symbolic.CBZ (Symbolic.X12, sumStringBufferDone);
        Symbolic.LDR (Symbolic.X15, Symbolic.X12, 0);
      ]
      @ ARM64Operands.loadImmediate Symbolic.X13 Int64.max_int
      @ [
          Symbolic.CMP_reg (Symbolic.X15, Symbolic.X13);
          Symbolic.B_cond_label (Symbolic.EQ, sumStringBufferDone);
        ]
      @ bufferRefcountUpdate
      @ [
          Symbolic.Label sumStringBufferDone;
          Symbolic.ADD_imm (Symbolic.X13, Symbolic.X27, 16);
          Symbolic.LDR (Symbolic.X14, Symbolic.X13, 0);
          Symbolic.STR (Symbolic.X14, Symbolic.X11, 0);
          Symbolic.STR (Symbolic.X11, Symbolic.X13, 0);
        ]
      @ leakDec
      @ [
          Symbolic.Label sumStringValueDone;
          Symbolic.LDR (Symbolic.X30, Symbolic.SP, 96);
          Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
          Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
          Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
          Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
          Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
          Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 112);
        ]
    else []
  in
  let leafPayload =
    releasePlanFieldFrom Symbolic.X3 0 "leaf_key" keyReleasePlan
    @ releaseDynamicValue Symbolic.X3 "leaf"
    @ releaseManagedValue Symbolic.X3 "leaf_value"
    @ releaseLeafTupleStringListValueInstrs @ releaseLeafSumStringValueInstrs
  in
  let collisionPayload =
    collisionLoop "collision_payload"
      (releaseDynamicValue Symbolic.X11 "collision")
    @ collisionLoop "collision_key"
        (releasePlanFieldFrom Symbolic.X11 0 "collision_key" keyReleasePlan)
    @ collisionLoop
        (match leafFixedBlockValueRelease with
        | Some _ -> "collision_generic_payload"
        | None -> "collision_root_payload")
        (releaseManagedValue Symbolic.X11 "collision_value")
  in
  let decrement addr offset =
    ARM64EmitReferenceCounts.decrementCount ~doneLabel:popOrRet ~addr
      ~count:Symbolic.X14 offset
  in
  let { ARM64EmitReferenceCounts.node; size; save; restore } =
    if isEmpty leafPayload && isEmpty collisionPayload then
      ARM64EmitReferenceCounts.scratchTraversal
    else ARM64EmitReferenceCounts.savedTraversal
  in
  [ Symbolic.Label helperLabel ]
  @ save
  @ [
      Symbolic.MOVZ (Symbolic.X1, 0, 0);
      Symbolic.CBZ (Symbolic.X0, popOrRet);
      Symbolic.Label loopCheck;
      Symbolic.AND_imm (node, Symbolic.X0, 0xFFFFFFFFFFFFFFF8L);
      Symbolic.CMP_reg (node, Symbolic.X27);
      Symbolic.B_cond_label (Symbolic.LT, popOrRet);
      Symbolic.CMP_reg (node, Symbolic.X28);
      Symbolic.B_cond_label (Symbolic.GE, popOrRet);
    ]
  @ dispatchRoot label Symbolic.X0 ~empty:popOrRet ~internal:internalTag
      ~collision:collisionTag
  (* Only the last owner needs the size and payload for recycling. *)
  @ decrement node 16
  @ [ Symbolic.MOVZ (size, 16, 0) ]
  @ leafPayload
  @ [
      Symbolic.MOVZ (Symbolic.X0, 0, 0);
      Symbolic.B_label freeNode;
      Symbolic.Label collisionTag;
      Symbolic.LDR (size, node, 0);
      Symbolic.ADD_shifted (Symbolic.X13, node, size, 4);
    ]
  @ decrement Symbolic.X13 8
  @ [ Symbolic.LSL_imm (size, size, 4); Symbolic.ADD_imm (size, size, 8) ]
  @ collisionPayload
  @ [
      Symbolic.MOVZ (Symbolic.X0, 0, 0);
      Symbolic.B_label freeNode;
      (* Internal nodes own child references only. The bitmap determines
         both the count offset and the number of children to traverse. *)
      Symbolic.Label internalTag;
      Symbolic.LDR (Symbolic.X13, node, 0);
    ]
  @ ARM64EmitInteger.popCount64 Symbolic.X12 Symbolic.X13
  @ [ Symbolic.ADD_shifted (Symbolic.X13, node, Symbolic.X12, 3) ]
  @ decrement Symbolic.X13 8
  @ [
      Symbolic.LSL_imm (size, Symbolic.X12, 3);
      Symbolic.ADD_imm (size, size, 8);
      Symbolic.MOVZ (Symbolic.X0, 0, 0);
      Symbolic.ADD_imm (Symbolic.X14, node, 8);
      Symbolic.Label collectLoop;
      Symbolic.CBZ (Symbolic.X12, freeNode);
      Symbolic.LDR (Symbolic.X8, Symbolic.X14, 0);
      Symbolic.CBZ (Symbolic.X8, nextChild);
      Symbolic.CBNZ (Symbolic.X0, pushChild);
      Symbolic.MOV_reg (Symbolic.X0, Symbolic.X8);
      Symbolic.B_label nextChild;
      Symbolic.Label pushChild;
    ]
  @ ARM64EmitReferenceCounts.pushChild Symbolic.X8
  @ [
      Symbolic.Label nextChild;
      Symbolic.ADD_imm (Symbolic.X14, Symbolic.X14, 8);
      Symbolic.SUB_imm (Symbolic.X12, Symbolic.X12, 1);
      Symbolic.B_label collectLoop;
      Symbolic.Label freeNode;
      Symbolic.LSR_imm (Symbolic.X13, size, 13);
      Symbolic.CBNZ (Symbolic.X13, skipFreeList);
      Symbolic.ADD_reg (Symbolic.X13, Symbolic.X27, size);
      Symbolic.LDR (Symbolic.X14, Symbolic.X13, 0);
      Symbolic.STR (Symbolic.X14, node, 0);
      Symbolic.STR (node, Symbolic.X13, 0);
      Symbolic.Label skipFreeList;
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
  @ restore @ [ Symbolic.RET ]

let generatePlannedDictRefCountDecHelper (helperLabel : string)
    (releasePlan : MemoryModel.rcReleasePlan) (ctx : codeGenContext) :
    Symbolic.instr list =
  match releasePlan with
  | MemoryModel.RootRelease
      ( _,
        MemoryModel.DictHeap,
        MemoryModel.DictPayloadRelease (keyRelease, valueRelease) ) ->
      let ( releaseLeafDynamicValue,
            releaseLeafListValue,
            releaseLeafDictValueHelper,
            releaseLeafClosureValue,
            releaseLeafStreamValue,
            leafFixedBlockValueRelease,
            releaseLeafTupleStringListValue,
            releaseLeafTupleStringListDictValue,
            releaseLeafSumStringValue ) =
        match valueRelease with
        | MemoryModel.NoReleasePlan ->
            (false, false, None, false, false, None, false, false, false)
        | MemoryModel.DynamicBufferRelease _ ->
            (true, false, None, false, false, None, false, false, false)
        | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
            ( false,
              false,
              Some (listDecHelperForReleasePlan valueRelease),
              false,
              false,
              None,
              false,
              false,
              false )
        | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
            ( false,
              false,
              Some (dictDecHelperForReleasePlan valueRelease),
              false,
              false,
              None,
              false,
              false,
              false )
        | MemoryModel.RecursiveRelease sourceType ->
            ( false,
              false,
              Some (recursiveNominalRefCountDecHelperLabel sourceType),
              false,
              false,
              None,
              false,
              false,
              false )
        | MemoryModel.RootRelease (_, MemoryModel.ClosureHeap, _) ->
            (false, false, None, true, false, None, false, false, false)
        | MemoryModel.RootRelease (_, MemoryModel.StreamHeap, _) ->
            (false, false, None, false, true, None, false, false, false)
        | MemoryModel.RootRelease
            ( _,
              MemoryModel.GenericHeap,
              MemoryModel.FixedBlockPayloadRelease (16, fieldReleases) )
          when releasePlanDynamicOperationAt 0 MemoryModel.DynamicStringBuffer
                 fieldReleases
               && releasePlanRootKindAt 8 MemoryModel.TaggedList fieldReleases
          ->
            ( false,
              false,
              None,
              false,
              false,
              Some (16, valueRelease),
              false,
              false,
              false )
        | MemoryModel.RootRelease
            ( _,
              MemoryModel.GenericHeap,
              MemoryModel.FixedBlockPayloadRelease (24, fieldReleases) )
          when releasePlanDynamicOperationAt 0 MemoryModel.DynamicStringBuffer
                 fieldReleases
               && releasePlanRootKindAt 8 MemoryModel.TaggedList fieldReleases
               && releasePlanRootKindAt 16 MemoryModel.DictHeap fieldReleases ->
            ( false,
              false,
              None,
              false,
              false,
              Some (24, valueRelease),
              false,
              false,
              false )
        | MemoryModel.RootRelease
            ( _,
              MemoryModel.GenericHeap,
              MemoryModel.BoxedSumPayloadRelease (_, fieldReleases, _) )
          when releasePlanDynamicOperationAt 8 MemoryModel.DynamicStringBuffer
                 fieldReleases ->
            ( false,
              false,
              None,
              false,
              false,
              Some (16, valueRelease),
              false,
              false,
              false )
        | MemoryModel.RootRelease (payloadSize, MemoryModel.GenericHeap, _) ->
            ( false,
              false,
              None,
              false,
              false,
              Some (payloadSize, valueRelease),
              false,
              false,
              false )
      in
      generateDictRefCountDecHelper helperLabel keyRelease
        releaseLeafDynamicValue releaseLeafListValue releaseLeafDictValueHelper
        releaseLeafClosureValue releaseLeafStreamValue
        leafFixedBlockValueRelease releaseLeafTupleStringListValue
        releaseLeafTupleStringListDictValue releaseLeafSumStringValue ctx
  | other ->
      Crash.crash
        (Printf.sprintf
           "ARM64 planned dict RefCountDec helper requires a DictHeap release \
            plan, got %s"
           (planText other))
