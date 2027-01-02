(* MIRIntegerFacts.ml - Normalize signed comparisons and masked zero tests. *)
[@@@warning "-4"]

open MIR

(* Result means left < right when strict, left <= right otherwise. Do not
   adjust the limit arithmetically, since either endpoint may overflow. *)
let ordered truth op left right =
  match (op, truth) with
  | Lt, true | Gte, false -> Some (left, right, true)
  | Lte, true | Gt, false -> Some (left, right, false)
  | Gt, true | Lte, false -> Some (right, left, true)
  | Gte, true | Lt, false -> Some (right, left, false)
  | _ -> None

let strictUpperBound truth op left right =
  match ordered truth op left right with
  | Some (Register index, limit, true) -> Some (index, limit)
  | _ -> None

(* The boolean says whether all masked bits are zero. A nonzero edge only
   determines an individual bit when the mask selects exactly that bit. *)
let incomingMask (cfg : cfg) predecessors label =
  let ( let* ) = Option.bind in
  match LabelMap.find_opt label predecessors with
  | Some [ predecessor ] when label <> cfg.entry -> (
      let* block = LabelMap.find_opt predecessor cfg.blocks in
      match block.terminator with
      | Branch (Register condition, yes, no) when yes <> no ->
          let* masked, equality =
            List.find_map
              (function
                | BinOp
                    ( dest,
                      ((Eq | Neq) as op),
                      Register reg,
                      Int64Const 0L,
                      AST.TInt64 )
                | BinOp
                    ( dest,
                      ((Eq | Neq) as op),
                      Int64Const 0L,
                      Register reg,
                      AST.TInt64 )
                  when dest = condition ->
                    Some (reg, op = Eq)
                | _ -> None)
              block.instrs
          in
          List.find_map
            (function
              | BinOp (dest, BitAnd, Register reg, Int64Const mask, AST.TInt64)
              | BinOp (dest, BitAnd, Int64Const mask, Register reg, AST.TInt64)
                when dest = masked ->
                  Some (reg, mask, yes = label = equality)
              | _ -> None)
            block.instrs
      | _ -> None)
  | _ -> None

(* Track the step in wrapping arithmetic. A range proof still has to
   establish that this particular step cannot wrap at the guard. *)
let constantStep op left right =
  match (op, left, right) with
  | Add, Register source, Int64Const amount
  | Add, Int64Const amount, Register source ->
      Some (source, amount)
  | Sub, Register source, Int64Const amount -> Some (source, Int64.neg amount)
  | _ -> None

let positivePowerOfTwo n = n > 1L && Int64.logand n (Int64.pred n) = 0L

let exactShift zeroBits divisor =
  if
    positivePowerOfTwo divisor
    && Int64.logand zeroBits (Int64.pred divisor) = Int64.pred divisor
  then Some (Int64.of_int (Int64.trailing_zeros divisor))
  else None
