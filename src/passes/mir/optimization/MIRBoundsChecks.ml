(* MIRBoundsChecks.ml - Combine the two signed comparisons of a native bounds check. *)

[@@@warning "-4"]

open MIR
module F = MIROptimizationFacts

let ordered truth = function
  | BinOp (_, op, left, right, AST.TInt64) -> (
      match (op, truth) with
      | Lt, true | Gte, false -> Some (left, right, true)
      | Lte, true | Gt, false -> Some (left, right, false)
      | Gt, true | Lte, false -> Some (right, left, true)
      | Gte, true | Lt, false -> Some (right, left, false)
      | _ -> None)
  | _ -> None

let apply (cfg : cfg) =
  let definitions =
    lazy
      (LabelMap.fold
         (fun _ block known ->
           List.fold_left
             (fun known instruction ->
               match F.getInstrDest instruction with
               | Some dest -> VRegMap.add dest instruction known
               | None -> known)
             known block.instrs)
         cfg.blocks VRegMap.empty)
  in
  let buffers =
    lazy
      (LabelMap.fold
         (fun _ block pointers ->
           List.fold_left
             (fun pointers -> function
               | StringToRawPtr (dest, _) | BlobToRawPtr (dest, _) ->
                   VRegSet.add dest pointers
               | _ -> pointers)
             pointers block.instrs)
         cfg.blocks VRegSet.empty)
  in
  let nonnegative = function
    | Int64Const value -> value >= 0L
    | Register reg -> (
        (* The two managed buffers share a nonnegative byte count at offset 8. *)
        match VRegMap.find_opt reg (Lazy.force definitions) with
        | Some (RawGet (_, Register ptr, Int64Const 8L, Some AST.TInt64)) ->
            VRegSet.mem ptr (Lazy.force buffers)
        | _ -> false)
    | _ -> false
  in
  let relation truth = function
    | Register reg ->
        Option.bind
          (VRegMap.find_opt reg (Lazy.force definitions))
          (ordered truth)
    | _ -> None
  in
  (* A negative signed index exceeds every nonnegative Int64 length when
     compared unsigned. In particular, an empty buffer rejects every index. *)
  let fuse dest op left right =
    let inBounds = op = And in
    match (relation inBounds left, relation inBounds right) with
    | Some (Int64Const 0L, index, false), Some (other, length, true)
    | Some (other, length, true), Some (Int64Const 0L, index, false)
      when index = other && nonnegative length ->
        Some
          (BinOp
             (dest, (if inBounds then Lt else Gte), index, length, AST.TUInt64))
    | _ -> None
  in
  let blocks, changed =
    LabelMap.fold
      (fun label block (blocks, changed) ->
        let changed, instrs =
          List.fold_left_map
            (fun changed instruction ->
              match instruction with
              | BinOp (dest, ((And | Or) as op), left, right, AST.TBool) -> (
                  match fuse dest op left right with
                  | Some replacement -> (true, replacement)
                  | None -> (changed, instruction))
              | _ -> (changed, instruction))
            changed block.instrs
        in
        (LabelMap.add label { block with instrs } blocks, changed))
      cfg.blocks (LabelMap.empty, false)
  in
  ((if changed then { cfg with blocks } else cfg), changed)
