(*
   ReleasePlanningTests.ml - Verify planned release outlining and cache behavior.
   Native record descriptors are compile-time metadata. This fixture locks the
   compact payload layout at ARM64 codegen: fields begin at byte zero and no
   descriptor immediate is materialized in the heap object.
*)
[@@@warning "-4-42"]

open Dark_compiler
open Fixtures
module L = LIR
module S = Symbolic
module M = StringOrder.Map
module G = Backend_Arm64_CodeGen

let testCompactRecordFieldsStartAtOffsetZero () =
  let records =
    M.singleton "Arm64CompactRecord"
      [ ("left", AST.TInt64); ("right", AST.TInt64) ]
  in
  let program =
    makeSimpleProgramWithRecords
      [
        L.HeapAlloc (L.Physical L.X1, 16);
        L.HeapStore (L.Physical L.X1, 0, L.Imm 10L, None);
        L.HeapStore (L.Physical L.X1, 8, L.Imm 20L, None);
      ]
      records
  in
  match generatePreparedARM64 target program with
  | Error error -> Error ("Compact record ARM64 lowering failed: " ^ error)
  | Ok instructions ->
      let offsets =
        List.filter_map
          (function S.STR (S.X9, S.X1, offset) -> Some offset | _ -> None)
          instructions
      in
      if offsets = [ 0; 8 ] then Ok ()
      else Error "Expected compact record field stores at offsets 0 and 8 only"

let emitsPlannedListHelperLabel instrs =
  List.exists
    (function
      | S.Label label | S.BL label ->
          Text.startsWith label "__dark_list_refcount_dec_plan_"
      | _ -> false)
    instrs

let requirements (func : L.functionDef) =
  Option.bind func.L.codegenFacts (fun facts ->
      facts.L.arm64RcHelperRequirements)

let helperNames func =
  requirements func
  |> Option.map (fun r ->
      M.bindings r.L.plannedGenericDecHelpers |> List.map fst)
  |> Option.value ~default:[]

let helperIds functions =
  AST.allocateFunctionIds
    (List.to_seq (List.map (fun (f : L.functionDef) -> f.L.id) functions))
    (List.to_seq (List.concat_map helperNames functions))

let instructions functions =
  List.concat_map
    (fun (func : L.functionDef) ->
      L.LabelMap.bindings func.L.cfg.L.blocks
      |> List.concat_map (fun (_, block) -> block.L.instrs))
    functions

let testSmallGenericReleasePlanRemainsInline () =
  let valueType = AST.TTuple [ AST.TString ] in
  let program =
    makeSimpleProgramWithVariants
      [
        L.RefCountDec
          (L.Physical L.X0, 8, L.GenericHeap, Some (rcMetadata valueType));
      ]
      M.empty
    |> ARM64PrepareFunctions.prepareARM64Program
  in
  let (L.Program (functions, _, _)) = program in
  match instructions functions with
  | [L.RefCountDec _] -> Ok ()
  | _ -> Error "Expected a small generic release to remain inline"

let testExpensiveGenericReleaseIsPreparedAsCall () =
  let valueType = AST.TTuple (List.init 32 (fun _ -> AST.TString)) in
  let source = L.Virtual 42 in
  let (L.Program (functions, _, _)) =
    makeSimpleProgramWithVariants
      [
        L.RefCountDec (source, 256, L.GenericHeap, Some (rcMetadata valueType));
      ]
      M.empty
    |> ARM64PrepareFunctions.prepareARM64Program
  in
  let ids = helperIds functions in
  let helpers =
    List.concat_map helperNames functions
    |> List.filter_map (fun name -> M.find_opt name ids)
  in
  match instructions functions with
  | [
   L.SaveRegs ([], []);
   L.ArgMoves [ (L.X0, L.Reg argMoveSource) ];
   L.Call (L.Physical L.X0, helperLabel, [ L.Reg callSource ]);
   L.RestoreRegs ([], []);
  ]
    when argMoveSource = source && callSource = source
         && List.mem helperLabel helpers ->
      Ok ()
  | _ ->
      Error
        "Expected an expensive generic release to become one allocator-visible \
         helper call"

let testOutlinedGenericReleaseUsesAllocatorLiveness () =
  let valueType = AST.TTuple (List.init 32 (fun _ -> AST.TString)) in
  let liveAcrossCall = L.Virtual 40
  and released = L.Virtual 41
  and result = L.Virtual 42 in
  let (L.Program (functions, variants, records)) =
    makeSimpleProgramWithVariants
      [
        L.Mov (liveAcrossCall, L.Imm 10L);
        L.Mov (released, L.Imm 0L);
        L.RefCountDec (released, 256, L.GenericHeap, Some (rcMetadata valueType));
        L.Add (result, liveAcrossCall, L.Imm 1L);
      ]
      M.empty
    |> ARM64PrepareFunctions.prepareARM64Program
  in
  let allocatedFunctions =
    List.map (RegisterAllocation.allocateRegisters Platform.ARM64) functions
  in
  let saves =
    instructions allocatedFunctions
    |> List.filter_map (function
      | L.SaveRegs (ints, floats) -> Some (ints, floats)
      | _ -> None)
  in
  match
    G.generateARM64 target (L.Program (allocatedFunctions, variants, records))
  with
  | Error error ->
      Error ("Allocated generic release helper lowering failed: " ^ error)
  | Ok generated -> (
      let saveAll =
        G.generatedProgramInstructions generated
        |> List.exists (function
          | S.STP_pre (_, _, S.SP, -128) -> true
          | _ -> false)
      in
      match saves with
      | [ (ints, []) ] when List.length ints < 7 && not saveAll -> Ok ()
      | _ -> Error "Expected allocator-selected caller saves")
