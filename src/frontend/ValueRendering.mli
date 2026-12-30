(* ValueRendering.mli - Interpreter-compatible result rendering.
   Builds monomorphic Dark functions for native eval and diagnostic boundaries. *)

(* A type as the interpreter's valueType prints it: `_` where it is not known. *)
val evalTypeArgText : AST.semanticType -> string
val runtimeFunctionNames : string list

val rewriteProgram :
  ?isCompiled:(string -> bool) ->
  ?probe:bool ->
  Types.indexedTypeRegistry ->
  Types.indexedSumTypeRegistry ->
  AST.semanticType ->
  CheckedAST.program ->
  CheckedAST.program

val rewriteDiagnosticRenderers :
  ?isCompiled:(string -> bool) ->
  Types.indexedTypeRegistry ->
  Types.indexedSumTypeRegistry ->
  CheckedAST.program ->
  CheckedAST.program
