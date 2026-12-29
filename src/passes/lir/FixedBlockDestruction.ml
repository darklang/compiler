(* FixedBlockDestruction.ml - Build shared LIR for outlined last-owner cleanup. *)

[@@@warning "-4"]

open MemoryModel

(* A recursive reference has no root representation of its own. Leave those
   direct fields and variant dispatch with the existing native destroyers. *)
let supportedField (FieldRelease (_, plan)) =
  match plan with
  | RecursiveRelease _ | DynamicBufferRelease (FixedSizeRoot _) -> false
  | NoReleasePlan | DynamicBufferRelease _ | RootRelease _ -> true

let lirKind = function
  | GenericHeap -> LIR.GenericHeap
  | TaggedList -> LIR.TaggedList
  | DictHeap -> LIR.DictHeap
  | ClosureHeap -> LIR.ClosureHeap
  | StreamHeap -> LIR.StreamHeap

let fieldRelease field plan =
  let metadata () =
    Some
      { releasePlanCacheKey = None; releasePlan = Some plan; sourceType = None }
  in
  match plan with
  | DynamicBufferRelease (DynamicStringBuffer | DynamicBlobBuffer) ->
      Some (LIR.RefCountDecString (LIR.Reg field), true)
  | DynamicBufferRelease DynamicIntBuffer ->
      Some (LIR.RefCountDecInt (LIR.Reg field), false)
  | NoReleasePlan
  | RootRelease
      ( _,
        GenericHeap,
        ( NoPayloadRelease | ClosurePayloadRelease _
        | TaggedListPayloadRelease _ | DictPayloadRelease _ ) ) ->
      None
  | RootRelease (size, kind, _) ->
      Some (LIR.RefCountDec (field, size, lirKind kind, metadata ()), false)
  | RecursiveRelease _ | DynamicBufferRelease (FixedSizeRoot _) ->
      Crash.crash "Unsupported field of a fixed-block LIR destroyer"

let makeFunction name size = function
  | RootRelease (payloadSize, GenericHeap, FixedBlockPayloadRelease (_, fields))
    when payloadSize = size && List.for_all supportedField fields ->
      let root = LIR.Virtual 0 in
      let blockLabel suffix = LIR.Label (name ^ "_" ^ suffix) in
      let entry = blockLabel "entry" in
      let addBlock label instrs terminator =
        LIR.LabelMap.add label { LIR.label; instrs; terminator }
      in
      let blocks, label, reversed =
        List.fold_left
          (fun (blocks, label, reversed) (index, FieldRelease (offset, plan)) ->
            let field = LIR.Virtual (index + 1) in
            match fieldRelease field plan with
            | None -> (blocks, label, reversed)
            | Some (release, false) ->
                ( blocks,
                  label,
                  release :: LIR.HeapLoad (field, root, offset) :: reversed )
            | Some (release, true) ->
                let drop = blockLabel ("release_" ^ string_of_int index) in
                let next = blockLabel ("after_" ^ string_of_int index) in
                let instrs =
                  List.rev (LIR.HeapLoad (field, root, offset) :: reversed)
                in
                let blocks =
                  blocks
                  |> addBlock label instrs (LIR.BranchZero (field, next, drop))
                  |> addBlock drop [ release ] (LIR.Jump next)
                in
                (blocks, next, []))
          (LIR.LabelMap.empty, entry, [])
          (List.mapi (fun index field -> (index, field)) fields)
      in
      let blocks =
        addBlock label
          (List.rev (LIR.RecycleFixedBlock (root, size) :: reversed))
          LIR.Ret blocks
      in
      Some
        {
          (* Runtime helpers are addressed by their backend labels. These
             standalone CFGs never enter the program's function-ID table. *)
          LIR.id = AST.functionId 0L;
          name;
          typedParams = [ { LIR.reg = root; typ = AST.TInternalRawPtr } ];
          cfg = { LIR.entry; blocks };
          stackSize = 0;
          usedCalleeSaved = [];
          codegenFacts = None;
        }
  | _ -> None
