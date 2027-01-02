(*
   ARM64EmitReferenceCounts.ml - Emit arm64 instructions for referencecounts operations.
*)
[@@@warning "-4"]

let isEmpty xs = xs = []

let int16 value =
  let low = value land 65535 in
  if low >= 32768 then low - 65536 else low

let uint16 value = value land 65535

open ARM64CodeGenTypes
open ARM64ClosureReferenceCounts
open ARM64ReleaseSelection
open LeakAccounting
open ARM64Operands

(* X0 carries the root and X1 the number of pending children. The helper
   preserves X2-X7, so this call has the same cost for every element type. *)
let callCollectionRelease helperLabel addr =
  let open Symbolic in
  let call =
    [ STP_pre (X0, X1, SP, -16) ]
    @ (if addr = X0 then [] else [ MOV_reg (X0, addr) ])
    @ [ BL helperLabel; LDP_post (X0, X1, SP, 16) ]
  in
  CBZ_offset (addr, List.length call + 1) :: call

type collectionTraversal = {
  node : Symbolic.reg;
  size : Symbolic.reg;
  save : Symbolic.instr list;
  restore : Symbolic.instr list;
}

(* Buffer recycling preserves the scratch registers used here. General
   payloads need a frame below the pending children: their destructors use
   these scratch registers and may call other collection helpers. *)
let scratchTraversal =
  let open Symbolic in
  { node = X10; size = X15; save = []; restore = [] }

let savedTraversal =
  let open Symbolic in
  {
    node = X3;
    size = X4;
    save =
      [ STP_pre (X2, X3, SP, -48); STP (X4, X5, SP, 16); STP (X6, X7, SP, 32) ];
    restore =
      [ LDP (X6, X7, SP, 32); LDP (X4, X5, SP, 16); LDP_post (X2, X3, SP, 48) ];
  }

(* The spare half of each aligned work-stack entry holds the old depth.
   A paired load restores it along with the next root. *)
let pushChild child =
  let open Symbolic in
  [ STP_pre (child, X1, SP, -16); ADD_imm (X1, X1, 1) ]

let popChild = Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 16)

(* Fall through to destruction only when the last owner releases the node. *)
let decrementCount ~doneLabel ~addr ~count offset =
  let open Symbolic in
  [
    LDR (count, addr, int16 offset);
    SUB_imm (count, count, 1);
    STR (count, addr, int16 offset);
    CBNZ (count, doneLabel);
  ]

(* The shared destruction body preserves X1-X9, including the traversal's
   live registers. *)
let decrementCollectionPayload ~doneLabel ~helperLabel ~addr ~count payloadSize
    =
  let open Symbolic in
  decrementCount ~doneLabel ~addr ~count payloadSize
  @ [
      STP_pre (X0, X30, SP, -16);
      MOV_reg (X0, addr);
      BL (genericDestroyHelperLabel helperLabel);
      LDP_post (X0, X30, SP, 16);
      Label doneLabel;
    ]

(* These leaf helpers take X9 and use only reserved scratch registers. *)
let callTaggedRetain helperLabel addrReg =
  let open Symbolic in
  if addrReg = X9 then [ BL helperLabel ]
  else [ MOV_reg (X9, addrReg); BL helperLabel ]

(*
   Generic RC increment for heap values.
   RcKind controls list-helper dispatch explicitly (no payload-size heuristics).
*)
let emitRefCountInc (_ctx : codeGenContext) (addr : LIR.reg) (payloadSize : int)
    (kind : LIR.rcKind) : (Symbolic.instr list, string) result =
  lirRegToARM64Reg addr
  |> Result.map (fun addrReg ->
      let tupleIncPath =
        [
          Symbolic.LDR (Symbolic.X15, addrReg, int16 payloadSize);
          Symbolic.ADD_imm (Symbolic.X15, Symbolic.X15, 1);
          Symbolic.STR (Symbolic.X15, addrReg, int16 payloadSize);
        ]
      in
      let retainTaggedRoot helperLabel =
        let call = callTaggedRetain helperLabel addrReg in
        Symbolic.CBZ_offset (addrReg, List.length call + 1) :: call
      in
      match kind with
      | LIR.TaggedList -> retainTaggedRoot listRefCountIncHelperLabel
      | LIR.DictHeap -> retainTaggedRoot dictRefCountIncHelperLabel
      | LIR.ClosureHeap ->
          let closureIncCall =
            [
              Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -96);
              Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.MOV_reg (Symbolic.X0, addrReg);
              Symbolic.BL closureRefCountIncHelperLabel;
              Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 96);
            ]
          in
          [ Symbolic.CBZ_offset (addrReg, List.length closureIncCall + 1) ]
          @ closureIncCall
      | LIR.GenericHeap | LIR.StreamHeap ->
          [ Symbolic.CBZ_offset (addrReg, 4) ] @ tupleIncPath)

(*
   Decrement ref count at [addr + payloadSize]
   Skip if addr is null (e.g., empty list = 0)
   When ref count hits 0, add block to free list for memory reuse
   Free list structure:
   - X27 = base of free list heads (32 slots × 8 bytes = 256 bytes)
   - Slot N contains head of free list for blocks of size (N+1)*8 bytes
   - sizeClassOffset = payloadSize (for 8-aligned payloads)
   - Freed blocks use first 8 bytes as next pointer
   Code structure (8 instructions, plus optional leak counter update):
   CBZ addr, +8                      ; If null, skip all 7 instructions
   LDR X15, [addr, payloadSize]      ; Load ref count
   SUB X15, X15, 1                   ; Decrement
   STR X15, [addr, payloadSize]      ; Store back
   CBNZ X15, +4                      ; If not zero, skip free list code (4 instrs)
   LDR X14, [X27, payloadSize]       ; Load current free list head
   STR X14, [addr, 0]                ; Store old head as next in freed block
   STR addr, [X27, payloadSize]      ; Update free list head to freed block
   (continue)
   Keep this expansion deferred. Most release kinds use a runtime
   helper, and complex generic roots are normally outlined below.
   Field-release helpers preserve X11 for nested parents. X10 holds
   variant tags and X12-X15 serve as scratch during traversal.
*)
let recycleFixedBlock ctx addr payloadSize =
  (if payloadSize >= 0 && payloadSize < freeListSize then
     [
       Symbolic.LDR (Symbolic.X14, Symbolic.X27, int16 payloadSize);
       Symbolic.STR (Symbolic.X14, addr, 0);
       Symbolic.STR (addr, Symbolic.X27, int16 payloadSize);
     ]
   else [])
  @ generateLeakCounterDec ctx

let emitRecycleFixedBlock ctx addr payloadSize =
  lirRegToARM64Reg addr
  |> Result.map (fun addrReg -> recycleFixedBlock ctx addrReg payloadSize)

let emitRefCountDecWithMode destroyOnly (ctx : codeGenContext) (addr : LIR.reg)
    (payloadSize : int) (kind : LIR.rcKind)
    (metadata : MemoryModel.rcMetadata option) :
    (Symbolic.instr list, string) result =
  lirRegToARM64Reg addr
  |> Result.map (fun addrReg ->
      let releasePlan = rcMetadataReleasePlan metadata in
      let tupleDecPath () =
        let releaseListFieldFromHelper (baseReg : Symbolic.reg)
            (fieldOffset : int) (helperLabel : string) : Symbolic.instr list =
          let fieldReg =
            if baseReg = Symbolic.X12 then Symbolic.X16 else Symbolic.X12
          in
          let callInstrs =
            [
              Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -128);
              Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.STP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 96);
              Symbolic.STP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 112);
              Symbolic.MOV_reg (Symbolic.X0, fieldReg);
              Symbolic.BL helperLabel;
              Symbolic.LDP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 112);
              Symbolic.LDP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 96);
              Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 128);
            ]
          in
          [
            Symbolic.LDR (fieldReg, baseReg, int16 fieldOffset);
            Symbolic.CBZ_offset (fieldReg, List.length callInstrs + 1);
          ]
          @ callInstrs
        in
        let releaseListFieldFromPlan (baseReg : Symbolic.reg)
            (fieldOffset : int) (fieldReleasePlan : MemoryModel.rcReleasePlan) :
            Symbolic.instr list =
          releaseListFieldFromHelper baseReg fieldOffset
            (listDecHelperForReleasePlan fieldReleasePlan)
        in
        let releaseDictFieldFromHelper (baseReg : Symbolic.reg)
            (fieldOffset : int) (helperLabel : string) : Symbolic.instr list =
          let fieldReg =
            if baseReg = Symbolic.X12 then Symbolic.X16 else Symbolic.X12
          in
          let callInstrs =
            [
              Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -128);
              Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.STP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 96);
              Symbolic.STP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 112);
              Symbolic.MOV_reg (Symbolic.X0, fieldReg);
              Symbolic.BL helperLabel;
              Symbolic.LDP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 112);
              Symbolic.LDP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 96);
              Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 128);
            ]
          in
          [
            Symbolic.LDR (fieldReg, baseReg, int16 fieldOffset);
            Symbolic.CBZ_offset (fieldReg, List.length callInstrs + 1);
          ]
          @ callInstrs
        in
        let releaseDictFieldFromPlan (baseReg : Symbolic.reg)
            (fieldOffset : int) (fieldReleasePlan : MemoryModel.rcReleasePlan) :
            Symbolic.instr list =
          releaseDictFieldFromHelper baseReg fieldOffset
            (dictDecHelperForReleasePlan fieldReleasePlan)
        in
        let releaseClosureFieldFrom (baseReg : Symbolic.reg) (fieldOffset : int)
            : Symbolic.instr list =
          let fieldReg =
            if baseReg = Symbolic.X12 then Symbolic.X16 else Symbolic.X12
          in
          let callInstrs =
            [
              Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -128);
              Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.STP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 96);
              Symbolic.STP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 112);
              Symbolic.MOV_reg (Symbolic.X0, fieldReg);
              Symbolic.BL closureRefCountDecHelperLabel;
              Symbolic.LDP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 112);
              Symbolic.LDP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 96);
              Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 128);
            ]
          in
          [
            Symbolic.LDR (fieldReg, baseReg, int16 fieldOffset);
            Symbolic.CBZ_offset (fieldReg, List.length callInstrs + 1);
          ]
          @ callInstrs
        in
        let releaseDynamicBufferFieldFrom (baseReg : Symbolic.reg)
            (fieldOffset : int) (operation : MemoryModel.rcOperation) :
            Symbolic.instr list =
          let open Symbolic in
          let body =
            LDR (X12, baseReg, int16 fieldOffset)
            :: HeapAllocation.releaseBuffer HeapAllocation.NullableBuffer
                 ~tagged:(operation = MemoryModel.DynamicIntBuffer)
                 X12 ~count:X15
                 (generateLeakCounterDec ctx)
          in
          if destroyOnly then body
          else
            (STP_pre (X12, X15, SP, -16) :: body)
            @ [ LDP_post (X12, X15, SP, 16) ]
        in
        let rec releaseFieldPlanFrom (baseReg : Symbolic.reg)
            (fieldOffset : int) (fieldReleasePlan : MemoryModel.rcReleasePlan) :
            Symbolic.instr list =
          match fieldReleasePlan with
          | MemoryModel.DynamicBufferRelease operation ->
              releaseDynamicBufferFieldFrom baseReg fieldOffset operation
          | MemoryModel.RootRelease (_, MemoryModel.TaggedList, _) ->
              releaseListFieldFromPlan baseReg fieldOffset fieldReleasePlan
          | MemoryModel.RootRelease (_, MemoryModel.DictHeap, _) ->
              releaseDictFieldFromPlan baseReg fieldOffset fieldReleasePlan
          | MemoryModel.RootRelease (_, MemoryModel.ClosureHeap, _) ->
              releaseClosureFieldFrom baseReg fieldOffset
          | MemoryModel.RootRelease (_, MemoryModel.StreamHeap, _) ->
              releaseListFieldFromHelper baseReg fieldOffset
                streamRefCountDecHelperLabel
          | MemoryModel.RootRelease
              ( childPayloadSize,
                MemoryModel.GenericHeap,
                MemoryModel.FixedBlockPayloadRelease _ )
          | MemoryModel.RootRelease
              ( childPayloadSize,
                MemoryModel.GenericHeap,
                MemoryModel.BoxedSumPayloadRelease _ ) ->
              releaseFixedBlockFieldWithPlan baseReg fieldOffset
                childPayloadSize fieldReleasePlan
          | MemoryModel.RecursiveRelease sourceType ->
              releaseListFieldFromHelper baseReg fieldOffset
                (recursiveNominalRefCountDecHelperLabel sourceType)
          | _ -> []
        and releaseBoxedSumVariantFieldsFrom (baseReg : Symbolic.reg)
            (variants : MemoryModel.rcBoxedSumVariantRelease list) :
            Symbolic.instr list =
          let releaseVariant (variant : MemoryModel.rcBoxedSumVariantRelease) :
              (int * Symbolic.instr list) option =
            let releaseInstrs =
              variant.MemoryModel.fieldReleases
              |> List.concat_map
                   (fun
                     (MemoryModel.FieldRelease (fieldOffset, fieldReleasePlan))
                   -> releaseFieldPlanFrom baseReg fieldOffset fieldReleasePlan)
            in
            if isEmpty releaseInstrs then None
            else Some (variant.MemoryModel.tag, releaseInstrs)
          in
          let rec variantCases (cases : (int * Symbolic.instr list) list) :
              Symbolic.instr list =
            match cases with
            | [] -> []
            | (tag, releaseInstrs) :: rest ->
                let restInstrs = variantCases rest in
                let branchToEnd =
                  if isEmpty restInstrs then []
                  else [ Symbolic.B (List.length restInstrs + 1) ]
                in
                let skip =
                  List.length releaseInstrs + List.length branchToEnd + 1
                in
                (if tag = 0 then [ Symbolic.CBNZ_offset (Symbolic.X10, skip) ]
                 else
                   [
                     Symbolic.CMP_imm (Symbolic.X10, uint16 tag);
                     Symbolic.B_cond (Symbolic.NE, skip);
                   ])
                @ releaseInstrs @ branchToEnd @ restInstrs
          in
          let cases = variants |> List.filter_map releaseVariant in
          if isEmpty cases then []
          else [ Symbolic.LDR (Symbolic.X10, baseReg, 0) ] @ variantCases cases
        and releaseFixedBlockFieldWithPlan (baseReg : Symbolic.reg)
            (fieldOffset : int) (childPayloadSize : int)
            (fieldReleasePlan : MemoryModel.rcReleasePlan) : Symbolic.instr list
            =
          let childFieldReleaseInstrs =
            match fieldReleasePlan with
            | MemoryModel.RootRelease
                ( _,
                  MemoryModel.GenericHeap,
                  MemoryModel.FixedBlockPayloadRelease (_, fieldReleases) ) ->
                fieldReleases
                |> List.concat_map
                     (fun
                       (MemoryModel.FieldRelease
                          (childFieldOffset, fieldReleasePlan))
                     ->
                       releaseFieldPlanFrom Symbolic.X11 childFieldOffset
                         fieldReleasePlan)
            | MemoryModel.RootRelease
                ( _,
                  MemoryModel.GenericHeap,
                  MemoryModel.BoxedSumPayloadRelease (_, _, variants) ) ->
                releaseBoxedSumVariantFieldsFrom Symbolic.X11 variants
            | _ -> []
          in
          let childLeakDec = generateLeakCounterDec ctx in
          let freeChild =
            (if isEmpty childFieldReleaseInstrs then []
             else
               [ Symbolic.MOV_reg (Symbolic.X11, Symbolic.X12) ]
               @ childFieldReleaseInstrs
               @ [ Symbolic.MOV_reg (Symbolic.X12, Symbolic.X11) ])
            @ (if childPayloadSize >= 0 && childPayloadSize < freeListSize then
                 freeListSlot Symbolic.X13 childPayloadSize
                 @ [
                     Symbolic.LDR (Symbolic.X14, Symbolic.X13, 0);
                     Symbolic.STR (Symbolic.X14, Symbolic.X12, 0);
                     Symbolic.STR (Symbolic.X12, Symbolic.X13, 0);
                   ]
               else [])
            @ childLeakDec
          in
          let afterDec =
            if isEmpty freeChild then []
            else
              [ Symbolic.CBNZ_offset (Symbolic.X15, List.length freeChild + 1) ]
              @ freeChild
          in
          let body =
            [
              Symbolic.LDR (Symbolic.X12, baseReg, int16 fieldOffset);
              Symbolic.CBZ_offset (Symbolic.X12, 3 + List.length afterDec + 1);
              Symbolic.LDR (Symbolic.X15, Symbolic.X12, int16 childPayloadSize);
              Symbolic.SUB_imm (Symbolic.X15, Symbolic.X15, 1);
              Symbolic.STR (Symbolic.X15, Symbolic.X12, int16 childPayloadSize);
            ]
            @ afterDec
          in
          [
            Symbolic.STP_pre (Symbolic.X10, Symbolic.X11, Symbolic.SP, -48);
            Symbolic.STP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 16);
            Symbolic.STP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 32);
          ]
          @ body
          @ [
              Symbolic.LDP (Symbolic.X14, Symbolic.X15, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X12, Symbolic.X13, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X10, Symbolic.X11, Symbolic.SP, 48);
            ]
        in
        (* Helper calls save X0-X11 and preserve callee-saved registers.
           Nested fixed-block releases save X11 before using it as their
           own base. Only move a root that traversal could overwrite. *)
        let base =
          match addrReg with
          | Symbolic.X0 | Symbolic.X1 | Symbolic.X2 | Symbolic.X3 | Symbolic.X4
          | Symbolic.X5 | Symbolic.X6 | Symbolic.X7 | Symbolic.X8 | Symbolic.X9
          | Symbolic.X11 | Symbolic.X19 | Symbolic.X20 | Symbolic.X21
          | Symbolic.X22 | Symbolic.X23 | Symbolic.X24 | Symbolic.X25
          | Symbolic.X26 ->
              addrReg
          | _ -> Symbolic.X11
        in
        let fields =
          match releasePlan with
          | Some
              (MemoryModel.RootRelease
                 ( _,
                   MemoryModel.GenericHeap,
                   MemoryModel.FixedBlockPayloadRelease (_, fields) )) ->
              List.concat_map
                (fun (MemoryModel.FieldRelease (offset, plan)) ->
                  releaseFieldPlanFrom base offset plan)
                fields
          | Some
              (MemoryModel.RootRelease
                 ( _,
                   MemoryModel.GenericHeap,
                   MemoryModel.BoxedSumPayloadRelease (_, _, variants) )) ->
              releaseBoxedSumVariantFieldsFrom base variants
          | _ -> []
        in
        let stableFieldReleaseInstrs =
          if base = addrReg || isEmpty fields then fields
          else
            [
              Symbolic.STP_pre (addrReg, Symbolic.X11, Symbolic.SP, -16);
              Symbolic.MOV_reg (Symbolic.X11, addrReg);
            ]
            @ fields
            @ [ Symbolic.LDP_post (addrReg, Symbolic.X11, Symbolic.SP, 16) ]
        in
        let releaseInstrs =
          stableFieldReleaseInstrs @ recycleFixedBlock ctx addrReg payloadSize
        in
        if destroyOnly then releaseInstrs
        else
          [
            Symbolic.LDR (Symbolic.X15, addrReg, int16 payloadSize);
            Symbolic.SUB_imm (Symbolic.X15, Symbolic.X15, 1);
            Symbolic.STR (Symbolic.X15, addrReg, int16 payloadSize);
          ]
          @
          if isEmpty releaseInstrs then []
          else
            [
              Symbolic.CBNZ_offset (Symbolic.X15, List.length releaseInstrs + 1);
            ]
            @ releaseInstrs
      in
      match kind with
      | LIR.TaggedList ->
          let releasePlan =
            requiredRcMetadataReleasePlan "TaggedList RefCountDec" metadata
          in
          let helperLabel =
            match releasePlan with
            | MemoryModel.RootRelease
                ( _,
                  _,
                  MemoryModel.TaggedListPayloadRelease
                    (MemoryModel.RootRelease (_, MemoryModel.GenericHeap, _) as
                     elementRelease) ) ->
                plannedListDecHelperLabelForReleasePlan elementRelease
            | _ -> listDecHelperForReleasePlan releasePlan
          in
          callCollectionRelease helperLabel addrReg
      | LIR.DictHeap ->
          let helperLabel =
            metadata
            |> requiredRcMetadataReleasePlan "DictHeap RefCountDec"
            |> dictDecHelperForReleasePlan
          in
          callCollectionRelease helperLabel addrReg
      | LIR.ClosureHeap ->
          let closureDecCall =
            [
              Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -96);
              Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.MOV_reg (Symbolic.X0, addrReg);
              Symbolic.BL closureRefCountDecHelperLabel;
              Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 96);
            ]
          in
          [ Symbolic.CBZ_offset (addrReg, List.length closureDecCall + 1) ]
          @ closureDecCall
      | LIR.StreamHeap ->
          let streamDecCall =
            [
              Symbolic.STP_pre (Symbolic.X0, Symbolic.X1, Symbolic.SP, -96);
              Symbolic.STP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.STP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.STP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.STP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.STP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.MOV_reg (Symbolic.X0, addrReg);
              Symbolic.BL streamRefCountDecHelperLabel;
              Symbolic.LDP (Symbolic.X10, Symbolic.X11, Symbolic.SP, 80);
              Symbolic.LDP (Symbolic.X8, Symbolic.X9, Symbolic.SP, 64);
              Symbolic.LDP (Symbolic.X6, Symbolic.X7, Symbolic.SP, 48);
              Symbolic.LDP (Symbolic.X4, Symbolic.X5, Symbolic.SP, 32);
              Symbolic.LDP (Symbolic.X2, Symbolic.X3, Symbolic.SP, 16);
              Symbolic.LDP_post (Symbolic.X0, Symbolic.X1, Symbolic.SP, 96);
            ]
          in
          [ Symbolic.CBZ_offset (addrReg, List.length streamDecCall + 1) ]
          @ streamDecCall
      | LIR.GenericHeap ->
          let inlineDecPath = tupleDecPath () in
          if destroyOnly then inlineDecPath
          else
            let cbzOffset = List.length inlineDecPath + 1 in
            [ Symbolic.CBZ_offset (addrReg, cbzOffset) ] @ inlineDecPath)

let emitRefCountDec = emitRefCountDecWithMode false

(* This entry receives a nonnull generic block whose count is already zero.
   X0 is a stable base, so dynamic-field release can use X12-X15 directly. *)
let emitGenericDestroy ctx payloadSize releasePlan =
  let metadata : MemoryModel.rcMetadata =
    {
      MemoryModel.releasePlanTypeKey = None;
      releasePlan = Some releasePlan;
      sourceType = None;
    }
  in
  emitRefCountDecWithMode true ctx (LIR.Physical LIR.X0) payloadSize
    LIR.GenericHeap (Some metadata)

(* Literal operands need no update. A register may still hold a literal
   at run time, so use the same checked operation as a managed field. *)
let emitBufferUpdate name update tagged = function
  | LIR.Imm 0L | LIR.StringSymbol _ -> Ok []
  | LIR.Reg reg ->
      let guard =
        if tagged then HeapAllocation.NullableBuffer
        else HeapAllocation.NonNullBuffer
      in
      lirRegToARM64Reg reg |> Result.map (update guard ~tagged)
  | _ ->
      Error ("dynamic buffer " ^ name ^ " requires StringSymbol or Reg operand")

let emitRefCountIncBuffer (_ctx : codeGenContext) =
  emitBufferUpdate "RefCountInc" HeapAllocation.retainBuffer

let emitRefCountDecBuffer ctx =
  emitBufferUpdate "RefCountDec" (fun guard ~tagged buffer ->
      let count =
        if buffer = Symbolic.X15 then Symbolic.X13 else Symbolic.X15
      in
      HeapAllocation.releaseBuffer guard ~tagged buffer ~count
        (generateLeakCounterDec ctx))

let emitRefCountIncString (ctx : codeGenContext) (str : LIR.operand) =
  emitRefCountIncBuffer ctx false str

let emitRefCountDecString (ctx : codeGenContext) (str : LIR.operand) =
  emitRefCountDecBuffer ctx false str

let emitRefCountIncInt (ctx : codeGenContext) (value : LIR.operand) =
  emitRefCountIncBuffer ctx true value

let emitRefCountDecInt (ctx : codeGenContext) (value : LIR.operand) =
  emitRefCountDecBuffer ctx true value
