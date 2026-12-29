(* X64PopCount.ml - Select hardware or portable 64-bit bitmap counts at runtime. *)

open X64Operands
module X = X86_64

let probeLabel = "__dark_probe_popcount"
let stateOffset = Int32.of_int popCountFeatureOffset

(* Counts the set bits in dst using two general-purpose scratch registers. *)
let software dst t1 t2 =
  [
    X.MOV_reg (t1, dst);
    X.SHR_imm (t1, 1);
    X.MOV_imm (t2, 0x5555555555555555L);
    X.AND_reg (t1, t2);
    X.SUB_reg (dst, t1);
    X.MOV_reg (t1, dst);
    X.MOV_imm (t2, 0x3333333333333333L);
    X.AND_reg (dst, t2);
    X.SHR_imm (t1, 2);
    X.AND_reg (t1, t2);
    X.ADD_reg (dst, t1);
    X.MOV_reg (t1, dst);
    X.SHR_imm (t1, 4);
    X.ADD_reg (dst, t1);
    X.MOV_imm (t2, 0x0f0f0f0f0f0f0f0fL);
    X.AND_reg (dst, t2);
    X.MOV_imm (t2, 0x0101010101010101L);
    X.IMUL_reg (dst, t2);
    X.SHR_imm (dst, 56);
  ]

(* The anonymous runtime mapping starts at zero. Probe on first use and
   cache +1 for POPCNT or -1 for the software path. *)
let select dest src fallback =
  let check = freshLabel "popcount_check" in
  let portable = freshLabel "popcount_software" in
  let hardware = freshLabel "popcount_hardware" in
  let doneLabel = freshLabel "popcount_done" in
  [
    X.Label check;
    X.CMP_mem_imm (freeListBase, stateOffset, 0l);
    X.Jcc (X.GT, hardware);
    X.Jcc (X.NE, portable);
    X.CALL probeLabel;
    X.JMP check;
    X.Label portable;
  ]
  @ fallback
  @ [
      X.JMP doneLabel; X.Label hardware; X.POPCNT (dest, src); X.Label doneLabel;
    ]

let inPlace dest t1 t2 = select dest dest (software dest t1 t2)

let emitLir dest src =
  Result.bind (resolveReg dest) (fun destReg ->
      Result.map
        (fun srcReg ->
          let t1 = arithmeticTempExcluding [ destReg ] in
          let t2 = arithmeticTempExcluding [ destReg; t1 ] in
          let saved = List.filter (fun r -> r <> scratch) [ t1; t2 ] in
          let move =
            if srcReg = destReg then [] else [ X.MOV_reg (destReg, srcReg) ]
          in
          select destReg srcReg
            (List.map (fun r -> X.PUSH r) saved
            @ move @ software destReg t1 t2
            @ List.rev_map (fun r -> X.POP r) saved))
        (resolveReg src))

let withProbe instructions =
  if List.mem (X.CALL probeLabel) instructions then
    (* CPUID leaf 1 reports POPCNT in ECX bit 23. Preserve the active
       operands and traversal registers across the first probe. *)
    instructions
    @ [
        X.Label probeLabel;
        X.PUSH X.RAX;
        X.PUSH X.RBX;
        X.PUSH X.RCX;
        X.PUSH X.RDX;
        X.MOV_imm32 (X.RAX, 1l);
        X.CPUID;
        X.SHR_imm (X.RCX, 23);
        X.AND_imm (X.RCX, 1l);
        X.LEA_index (X.RCX, X.RCX, X.RCX, 1, -1l);
        X.MOV_store (freeListBase, stateOffset, X.RCX);
        X.POP X.RDX;
        X.POP X.RCX;
        X.POP X.RBX;
        X.POP X.RAX;
        X.RET;
      ]
  else instructions
