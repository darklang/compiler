(* CodegenProfile.ml - Aggregate measured costs without retaining compiler products. *)
type t = {
  mutable functions : CompilerOptions.codegenFunctionMetric list;
  operations : (string * string * string, int * int * int64) Hashtbl.t;
}

let create () = { functions = []; operations = Hashtbl.create 16 }

let recordOp profile functionName opcode detail count elapsed =
  let key = (functionName, opcode, detail) in
  let occurrences, instructions, ticks =
    Option.value ~default:(0, 0, 0L) (Hashtbl.find_opt profile.operations key)
  in
  Hashtbl.replace profile.operations key
    (occurrences + 1, instructions + count, Int64.add ticks elapsed)

let recordFunction profile (func : LIR.functionDef) elapsed
    symbolicInstructionCount =
  let lirInstructionCount =
    LIR.LabelMap.fold
      (fun _ (block : LIR.basicBlock) count ->
        count + List.length block.LIR.instrs + 1)
      func.LIR.cfg.LIR.blocks 0
  in
  profile.functions <-
    {
      CompilerOptions.functionName = func.LIR.name;
      elapsed;
      lirInstructionCount;
      symbolicInstructionCount;
    }
    :: profile.functions

let functions profile = List.rev profile.functions

let operations profile =
  Hashtbl.to_seq profile.operations
  |> List.of_seq
  |> List.sort (fun (a, _) (b, _) -> compare a b)
  |> List.map
       (fun
         ( (functionName, opcode, detail),
           (occurrences, symbolicInstructionCount, elapsed) )
       ->
         {
           CompilerOptions.functionName;
           opcode;
           detail;
           occurrences;
           symbolicInstructionCount;
           elapsed;
         })
