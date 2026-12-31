(* MIRMemoryForwarding.ml - Forward and remove overwritten stores to fresh heap words. *)
[@@@warning "-4"]

open MIR
module F = MIROptimizationFacts
module Offsets = Map.Make (Int)
module Positions = Set.Make (Int)

type storedWord = {
  value : operand;
  storedType : AST.semanticType option;
  position : int;
}

type allocation = { size : int; words : storedWord Offsets.t }

let fitsWord allocation offset =
  offset >= 0 && offset mod 8 = 0 && offset <= allocation.size - 8

let forwardValue stored loadType =
  match (stored.storedType, loadType, stored.value) with
  (* Tuple and record projections use None for a whole general-purpose
     register. Forwarding the original register retains allocation identity
     for ownership analysis, even for a pointer stored in several fields. *)
  | None, None, Register _ -> Some stored.value
  | ( Some AST.TFloat64,
      Some AST.TFloat64,
      ((Register _ | FloatSymbol _) as value) ) ->
      Some value
  | None, Some AST.TBool, (BoolConst _ | Register _) -> Some stored.value
  | None, Some AST.TBool, Int64Const 0L -> Some (BoolConst false)
  | None, Some AST.TBool, Int64Const 1L -> Some (BoolConst true)
  | ( None,
      Some
        ( AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8
        | AST.TUInt16 | AST.TUInt32 | AST.TUInt64 | AST.TChar | AST.TDateTime ),
      (Int64Const _ | Register _) ) ->
      Some stored.value
  | _ -> None

let optimizeBlock block =
  if
    not (List.exists (function HeapAlloc _ -> true | _ -> false) block.instrs)
  then block
  else
    let rec visit position fresh dead reversed = function
      | [] ->
          List.filter_map
            (fun (position, instruction) ->
              if Positions.mem position dead then None else Some instruction)
            reversed
          |> List.rev
      | instruction :: rest ->
          let invalidate fresh =
            F.foldInstrUses
              (fun known reg -> VRegMap.remove reg known)
              fresh instruction
          in
          let instruction, fresh, dead =
            match instruction with
            | HeapAlloc
                ( address,
                  (MemoryModel.Counted (size, _) | MemoryModel.Uncounted size)
                ) ->
                ( instruction,
                  VRegMap.add address { size; words = Offsets.empty } fresh,
                  dead )
            | HeapStore (address, offset, value, storedType) -> (
                (* Storing an address exposes that object, even in a different
                   fresh allocation which later escapes. *)
                let fresh =
                  match value with
                  | Register reg -> VRegMap.remove reg fresh
                  | _ -> fresh
                in
                match VRegMap.find_opt address fresh with
                | Some allocation when fitsWord allocation offset ->
                    let dead =
                      match Offsets.find_opt offset allocation.words with
                      | Some
                          {
                            value =
                              ( Register _ | Int64Const _ | BoolConst _
                              | FloatSymbol _ );
                            position;
                            _;
                          } ->
                          Positions.add position dead
                      | Some _ -> dead
                      | None -> dead
                    in
                    let words =
                      Offsets.add offset
                        { value; storedType; position }
                        allocation.words
                    in
                    ( instruction,
                      VRegMap.add address { allocation with words } fresh,
                      dead )
                | _ -> (instruction, VRegMap.remove address fresh, dead))
            | HeapLoad (dest, address, offset, typ) -> (
                match VRegMap.find_opt address fresh with
                | Some allocation when fitsWord allocation offset -> (
                    match
                      Option.bind (Offsets.find_opt offset allocation.words)
                        (fun stored -> forwardValue stored typ)
                    with
                    | Some value -> (Mov (dest, value, typ), fresh, dead)
                    | None ->
                        let words = Offsets.remove offset allocation.words in
                        ( instruction,
                          VRegMap.add address { allocation with words } fresh,
                          dead ))
                | _ -> (instruction, VRegMap.remove address fresh, dead))
            | _ -> (instruction, invalidate fresh, dead)
          in
          visit (position + 1) fresh dead
            ((position, instruction) :: reversed)
            rest
    in
    {
      block with
      instrs = visit 0 VRegMap.empty Positions.empty [] block.instrs;
    }

let apply cfg =
  let changed = ref false in
  let blocks =
    LabelMap.map
      (fun block ->
        let after = optimizeBlock block in
        if compare after.instrs block.instrs <> 0 then changed := true;
        after)
      cfg.blocks
  in
  ({ cfg with blocks }, !changed)
