(* MIRBoundsChecks.ml - Combine native bounds checks and adjacent integer equalities. *)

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

(* Treat a word equality as a singleton interval. Endpoints and adjacency
   wrap modulo 2^64, so [-1, 0] works just like [0, 1]. *)
let interval ranges = function
  | Some (BinOp (_, Eq, Register x, Int64Const k, (AST.TInt64 | AST.TUInt64)))
  | Some (BinOp (_, Eq, Int64Const k, Register x, (AST.TInt64 | AST.TUInt64)))
    ->
      Some (x, k, k)
  | Some (BinOp (dest, Or, _, _, AST.TBool)) -> VRegMap.find_opt dest ranges
  | _ -> None

let adjacent ranges left right =
  match (interval ranges left, interval ranges right) with
  | Some (x, lo, hi), Some (y, lo', hi') when x = y ->
      if Int64.succ hi = lo' then Some (x, lo, hi')
      else if Int64.succ hi' = lo then Some (x, lo', hi)
      else None
  | _ -> None

let apply ~firstFree (cfg : cfg) =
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
  let definition = function
    | Register reg -> VRegMap.find_opt reg (Lazy.force definitions)
    | _ -> None
  in
  (* A negative signed index exceeds every nonnegative Int64 length when
     compared unsigned. In particular, an empty buffer rejects every index. *)
  let fuse dest op left right =
    let inBounds = op = And in
    let relation instr = Option.bind instr (ordered inBounds) in
    match (relation left, relation right) with
    | Some (Int64Const 0L, index, false), Some (other, length, true)
    | Some (other, length, true), Some (Int64Const 0L, index, false)
      when index = other && nonnegative length ->
        Some
          (BinOp
             (dest, (if inBounds then Lt else Gte), index, length, AST.TUInt64))
    | _ -> None
  in
  let candidate = function
    | BinOp (_, (And | Or), _, _, AST.TBool) -> true
    | _ -> false
  in
  let rec rewrite regs ranges changed acc = function
    | [] -> (regs, changed, List.rev acc)
    | (BinOp (dest, ((And | Or) as op), a, b, AST.TBool) as instr) :: rest -> (
        let left = definition a and right = definition b in
        match if op = Or then adjacent ranges left right else None with
        | Some ((x, lo, hi) as range) ->
            (* Unsigned (x - lo) <= hi - lo is exact even across zero.
               Keep the input definitions for other users. DCE removes
               unused prefixes of a longer chain. *)
            let temp, regs = freshReg (Lazy.force regs) in
            let offset =
              BinOp (temp, Sub, Register x, Int64Const lo, AST.TUInt64)
            in
            let test =
              BinOp
                ( dest,
                  Lte,
                  Register temp,
                  Int64Const (Int64.sub hi lo),
                  AST.TUInt64 )
            in
            rewrite
              (lazy regs)
              (VRegMap.add dest range ranges)
              true (test :: offset :: acc) rest
        | None -> (
            match fuse dest op left right with
            | Some replacement ->
                rewrite regs ranges true (replacement :: acc) rest
            | None -> rewrite regs ranges changed (instr :: acc) rest))
    | instr :: rest -> rewrite regs ranges changed (instr :: acc) rest
  in
  let blocks, _ =
    LabelMap.fold
      (fun label block ((blocks, regs) as state) ->
        if not (List.exists candidate block.instrs) then state
        else
          match rewrite regs VRegMap.empty false [] block.instrs with
          | regs, true, instrs ->
              (LabelMap.add label { block with instrs } blocks, regs)
          | _, false, _ -> state)
      cfg.blocks
      ( cfg.blocks,
        lazy
          (RegGen (max (Lazy.force firstFree) (MIRInduction.nextRegisterId cfg)))
      )
  in
  if blocks == cfg.blocks then (cfg, false) else ({ cfg with blocks }, true)
