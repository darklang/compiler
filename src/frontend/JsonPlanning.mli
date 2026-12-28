(* JsonPlanning.mli - monomorphic, type-directed JSON conversion plans. *)
(* [generics] are generic fns from outside the program that it may call. *)
val rewriteProgram :
  ?generics:SpecializationIdentity.genericFuncDefs ->
  Types.typeCheckEnv ->
  CheckedAST.program ->
  (CheckedAST.program, string) result
