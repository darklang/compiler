(* A library caller must preserve live registers across the actual callee,
   even when this executable replaces the body behind its function ID. *)
[@@@warning "-42"]

open Dark_compiler
module A = ARM64CalleeClobbers

let () =
  let callee = AST.namedFunctionId "called" in
  let entry = LIR.Label "entry" in
  let call = LIR.Call (LIR.Physical LIR.X0, callee, []) in
  let saved = [ LIR.X1; LIR.X2 ] in
  let instructions regs =
    [ LIR.SaveRegs (regs, []); call; LIR.RestoreRegs (regs, []) ]
  in
  let block =
    { LIR.label = entry; instrs = instructions saved; terminator = LIR.Ret }
  in
  let caller : LIR.functionDef =
    {
      LIR.id = AST.namedFunctionId "caller";
      LIR.name = "caller";
      typedParams = [];
      cfg = { LIR.entry; blocks = LIR.LabelMap.singleton entry block };
      stackSize = 0;
      usedCalleeSaved = [];
      codegenFacts = None;
    }
  in
  let known regs =
    FunctionIdMap.add callee
      { A.ints = A.ofInts regs; floats = 0L }
      FunctionIdMap.empty
  in
  let prepared =
    match A.prepare (known [ LIR.X1 ]) [ caller ] with
    | [ result ] -> fun _ -> Some result
    | _ -> failwith "Expected one prepared caller"
  in
  let check writes expected =
    match A.refineWithKnown ~prepared (Some writes) [ caller ] with
    | [ fn ] -> (
        match LIR.LabelMap.find_opt entry fn.LIR.cfg.LIR.blocks with
        | Some result when result.LIR.instrs = instructions expected -> ()
        | _ -> failwith "Incorrect caller saves for this executable")
    | _ -> failwith "Expected one refined caller"
  in
  check (known [ LIR.X1 ]) [ LIR.X1 ];
  check (known [ LIR.X2 ]) [ LIR.X2 ];
  check FunctionIdMap.empty saved
