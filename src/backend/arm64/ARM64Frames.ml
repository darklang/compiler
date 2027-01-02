(*
   ARM64Frames.ml - Generate aligned frames and callee-saved register handling.
*)
open ARM64Operands

let add a b = Int32.to_int (Int32.add (Int32.of_int a) (Int32.of_int b))
let mul a b = Int32.to_int (Int32.mul (Int32.of_int a) (Int32.of_int b))

let int16 value =
  let low = value land 0xffff in
  if low >= 0x8000 then low - 0x10000 else low

(*
   Generate STP instructions to save callee-saved register pairs
   Returns instructions and total bytes pushed
   Process in pairs. If odd number, pad with X27 (or just save single)
   Single register: use STR instead of STP
*)
let generateCalleeSavedSaves regs =
  let rec savePairs remaining offset acc =
    match remaining with
    | [] -> (List.rev acc, offset)
    | [ single ] ->
        let instr =
          Symbolic.STR (lirPhysRegToARM64Reg single, Symbolic.SP, int16 offset)
        in
        (List.rev (instr :: acc), add offset 8)
    | r1 :: r2 :: rest ->
        let instr =
          Symbolic.STP
            ( lirPhysRegToARM64Reg r1,
              lirPhysRegToARM64Reg r2,
              Symbolic.SP,
              int16 offset )
        in
        savePairs rest (add offset 16) (instr :: acc)
  in
  if regs = [] then ([], 0) else savePairs regs 0 []

(*
   Generate LDP instructions to restore callee-saved register pairs
*)
let generateCalleeSavedRestores regs =
  let rec restorePairs remaining offset acc =
    match remaining with
    | [] -> List.rev acc
    | [ single ] ->
        let instr =
          Symbolic.LDR (lirPhysRegToARM64Reg single, Symbolic.SP, int16 offset)
        in
        List.rev (instr :: acc)
    | r1 :: r2 :: rest ->
        let instr =
          Symbolic.LDP
            ( lirPhysRegToARM64Reg r1,
              lirPhysRegToARM64Reg r2,
              Symbolic.SP,
              int16 offset )
        in
        restorePairs rest (add offset 16) (instr :: acc)
  in
  if regs = [] then [] else restorePairs regs 0 []

(*
   Calculate stack space needed for callee-saved registers (16-byte aligned)
   16-byte aligned
*)
let calleeSavedStackSpace regs =
  let count = List.length regs in
  if count = 0 then 0 else mul (add (mul count 8) 15 / 16) 16

let floatCalleeSavedStackSpace regs =
  let count = List.length regs in
  if count = 0 then 0 else mul (add (mul count 8) 15 / 16) 16

let generateFloatCalleeSavedSaves regs baseOffset =
  let rec emit remaining offset =
    match remaining with
    | [] -> []
    | [ reg ] ->
        [
          Symbolic.STR_fp
            (lirPhysFPRegToARM64FReg reg, Symbolic.SP, int16 offset);
        ]
    | first :: second :: rest ->
        Symbolic.STP_fp
          ( lirPhysFPRegToARM64FReg first,
            lirPhysFPRegToARM64FReg second,
            Symbolic.SP,
            int16 offset )
        :: emit rest (add offset 16)
  in
  emit regs baseOffset

let generateFloatCalleeSavedRestores regs baseOffset =
  let rec emit remaining offset =
    match remaining with
    | [] -> []
    | [ reg ] ->
        [
          Symbolic.LDR_fp
            (lirPhysFPRegToARM64FReg reg, Symbolic.SP, int16 offset);
        ]
    | first :: second :: rest ->
        Symbolic.LDP_fp
          ( lirPhysFPRegToARM64FReg first,
            lirPhysFPRegToARM64FReg second,
            Symbolic.SP,
            int16 offset )
        :: emit rest (add offset 16)
  in
  emit regs baseOffset

(* FP still points at the frame record above the spill area. The first
   saved pair is at offset zero from the final SP, so its pre-indexed store
   can allocate the whole extra area. Pair offsets are signed, scaled by 8. *)
let generatePrologue usedCalleeSaved usedCalleeSavedF stackSize =
  let saveFpLr =
    [ Symbolic.STP_pre (Symbolic.X29, Symbolic.X30, Symbolic.SP, -16) ]
  in
  let setFp = [ Symbolic.MOV_reg (Symbolic.X29, Symbolic.SP) ] in
  let calleeSavedSpace = calleeSavedStackSpace usedCalleeSaved in
  let totalExtraStack =
    add
      (add stackSize calleeSavedSpace)
      (floatCalleeSavedStackSpace usedCalleeSavedF)
  in
  let allocStack =
    if totalExtraStack > 4095 then
      Symbolic.SUB_imm12 (Symbolic.SP, Symbolic.SP, totalExtraStack lsr 12)
      ::
      (if totalExtraStack land 4095 > 0 then
         [
           Symbolic.SUB_imm (Symbolic.SP, Symbolic.SP, totalExtraStack land 4095);
         ]
       else [])
    else if totalExtraStack > 0 then
      [ Symbolic.SUB_imm (Symbolic.SP, Symbolic.SP, totalExtraStack) ]
    else []
  in
  let saveCalleeSavedInstrs, _ = generateCalleeSavedSaves usedCalleeSaved in
  let saveFloatInstrs =
    generateFloatCalleeSavedSaves usedCalleeSavedF calleeSavedSpace
  in
  let saves =
    match[@warning "-4"] (allocStack, saveCalleeSavedInstrs) with
    | ( [ Symbolic.SUB_imm (Symbolic.SP, Symbolic.SP, bytes) ],
        Symbolic.STP (first, second, Symbolic.SP, 0) :: rest )
      when bytes <= 512 && bytes mod 8 = 0 ->
        Symbolic.STP_pre (first, second, Symbolic.SP, -bytes) :: rest
    | _ -> allocStack @ saveCalleeSavedInstrs
  in
  saveFpLr @ setFp @ saves @ saveFloatInstrs

(* Restore the bottom pair last so every other restore still uses the
   original SP. The positive writeback limit is one word smaller than
   the negative limit, so a 512-byte allocation needs a separate ADD. *)
let generateEpilogue usedCalleeSaved usedCalleeSavedF stackSize =
  let calleeSavedSpace = calleeSavedStackSpace usedCalleeSaved in
  let restoreCalleeSavedInstrs = generateCalleeSavedRestores usedCalleeSaved in
  let restoreFloatInstrs =
    generateFloatCalleeSavedRestores usedCalleeSavedF calleeSavedSpace
  in
  let totalExtraStack =
    add
      (add stackSize calleeSavedSpace)
      (floatCalleeSavedStackSpace usedCalleeSavedF)
  in
  let deallocStack =
    (* the frame pointer is where SP was before the allocation *)
    if totalExtraStack > 4095 then
      [ Symbolic.ADD_imm (Symbolic.SP, Symbolic.X29, 0) ]
    else if totalExtraStack > 0 then
      [ Symbolic.ADD_imm (Symbolic.SP, Symbolic.SP, totalExtraStack) ]
    else []
  in
  let restores =
    match[@warning "-4"] (restoreCalleeSavedInstrs, deallocStack) with
    | ( Symbolic.LDP (first, second, Symbolic.SP, 0) :: rest,
        [ Symbolic.ADD_imm (Symbolic.SP, Symbolic.SP, bytes) ] )
      when bytes <= 504 && bytes mod 8 = 0 ->
        rest @ [ Symbolic.LDP_post (first, second, Symbolic.SP, bytes) ]
    | _ -> restoreCalleeSavedInstrs @ deallocStack
  in
  restoreFloatInstrs @ restores
  @ [
      Symbolic.LDP_post (Symbolic.X29, Symbolic.X30, Symbolic.SP, 16);
      Symbolic.RET;
    ]
