(* PrintInsertion.mli - Add generated output and layout probes before SSA RC. *)
val insertInEntry :
  TypeRegistries.functionIdRegistry ->
  TypeRegistries.functionNameRegistry ->
  RcTypeFacts.typeContext ->
  CompilerOptions.nativeLayoutProbe ->
  AST.functionId ->
  SSAANF.functionDef list ->
  (SSAANF.functionDef list, string) result
