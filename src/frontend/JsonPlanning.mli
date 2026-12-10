(* JsonPlanning.mli - monomorphic, type-directed JSON conversion plans. *)
class planningSession : object
  method tryFind : string -> CheckedAST.functionDef list option
  method store : string -> CheckedAST.functionDef list -> unit
  method count : int
  method hitCount : int
  method missCount : int
  method dispose : unit
end

(* [generics] are generic fns from outside the program that it may call. *)
val rewriteProgramWithSession :
  ?generics:SpecializationIdentity.genericFuncDefs ->
  planningSession option ->
  Types.typeCheckEnv ->
  CheckedAST.program ->
  (CheckedAST.program, string) result

val rewriteProgram :
  Types.typeCheckEnv ->
  CheckedAST.program ->
  (CheckedAST.program, string) result
