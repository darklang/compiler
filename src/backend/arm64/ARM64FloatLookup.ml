(* ARM64FloatLookup.ml - Lower dense signed decision trees to inline Float tables. *)
[@@@warning "-4"]

(* The lower clamp must precede subtraction. The distance from a negative
   base to a large positive input may then need all 64 unsigned bits. Only
   IP0/IP1 and the original result register are written, so allocated call
   sites need no extra saves. *)
let emit label base last words =
  let open Symbolic in
  ARM64Operands.loadImmediate X16 base
  @ [ CMP_reg (X0, X16); CSEL (X17, X16, X0, LT); SUB_reg (X17, X17, X16) ]
  @ ARM64Operands.loadImmediate X16 (Int64.of_int last)
  @ [
      CMP_reg (X17, X16);
      CSEL (X17, X16, X17, HI);
      ADR (X16, CodeLabel label);
      ADD_shifted (X16, X16, X17, 3);
      LDR_fp (D0, X16, 0);
      RET;
      Label label;
    ]
  @ words

(* Visit the high side first so prepending each little-endian pair builds
   the final table in index order. Each pending left subtree supplies the
   next lower cut. Adjacent cuts must be consecutive, except that the two
   outer leaves extend to infinity. Bound the walk by the CFG size even
   for a loop or a shared subtree. *)
let collect (cfg : LIR.cfg) key cut low high =
  (* Eight leaves amortize the clamps and address calculation. *)
  let minLeaves = 8 in
  let open LIR in
  let rec visit budget label pending upper count words =
    if budget <= 0 then None
    else
      match LabelMap.find_opt label cfg.blocks with
      | Some
          {
            instrs = [ Cmp (reg, Imm pivot) ];
            terminator = CondBranch (LT, left, right);
            _;
          }
        when reg = key ->
          visit (budget - 1) right ((pivot, left) :: pending) upper count words
      | Some { instrs = [ FLoad (FPhysical D0, value) ]; terminator = Ret; _ }
        -> (
          let bits = Int64.bits_of_float value in
          let words =
            Symbolic.LiteralWord (Int64.to_int32 bits)
            :: Symbolic.LiteralWord
                 (Int64.to_int32 (Int64.shift_right_logical bits 32))
            :: words
          in
          match (pending, upper) with
          | (pivot, left) :: rest, _
            when pivot <> Int64.min_int
                 && Option.fold ~none:true
                      ~some:(fun bound -> pivot = Int64.pred bound)
                      upper ->
              visit (budget - 1) left rest (Some pivot) (count + 1) words
          | [], Some first when count + 1 >= minLeaves ->
              Some (Int64.pred first, count, words)
          | _ -> None)
      | _ -> None
  in
  let size = LabelMap.cardinal cfg.blocks in
  if size < (2 * minLeaves) - 1 then None
  else visit (size - 1) high [ (cut, low) ] None 0 []

let lower (cfg : LIR.cfg) =
  let open LIR in
  let table key cut low high =
    let (Label label) = cfg.entry in
    Option.map
      (fun (base, last, words) -> emit label base last words)
      (collect cfg key cut low high)
  in
  match LabelMap.find_opt cfg.entry cfg.blocks with
  | Some
      {
        instrs = [ Mov (key, Reg (Physical X0)); Cmp (reg, Imm cut) ];
        terminator = CondBranch (LT, low, high);
        _;
      }
    when key = reg ->
      table key cut low high
  | Some
      {
        instrs = [ Cmp (Physical X0, Imm cut) ];
        terminator = CondBranch (LT, low, high);
        _;
      } ->
      table (Physical X0) cut low high
  | _ -> None
