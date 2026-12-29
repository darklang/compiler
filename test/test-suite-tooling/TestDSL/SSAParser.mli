(* SSAParser.mli - Parse compact, single-block SSA fixtures. *)
val parseTempId : string -> (Dark_compiler.ANF.tempId, string) result
val parseSSA : string -> (Dark_compiler.SSAANF.functionDef, string) result
