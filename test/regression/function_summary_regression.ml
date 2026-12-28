(* Check exact literal bits when merging direct-call facts. *)
open Dark_compiler
module C = FunctionSummary
let require condition message = if not condition then failwith message
let () =
  let summary f =
    {
      C.unknownSummary with
      C.constantReturn = Some (AST.TFloat64, MIR.FloatSymbol f);
    }
  in
  require
    (not (C.functionSummaryEquals (summary 0.) (summary (-0.))))
    "Constant-return facts conflated the two floating-point zeros";
  require
    (C.functionSummaryEquals (summary nan) (summary nan))
    "Constant-return facts failed to recognize identical NaN bits"
