(* SSAScalarFold.mli - Lower closed specialized folds with a scalar tuple accumulator. *)

val lower :
  string FunctionIdMap.t ->
  AST.functionId FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list * AST.functionId FunctionIdMap.t
