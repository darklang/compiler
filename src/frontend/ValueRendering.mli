(* ValueRendering.mli - Interpreter-compatible result rendering.
   Builds monomorphic Dark functions for native eval and diagnostic boundaries. *)

(* A type as the interpreter's valueType prints it: `_` where it is not known. *)
val evalTypeArgText : AST.semanticType -> string
val runtimeFunctionNames : string list

(* Structural names before applying the current view's trait aliases. *)
type shapes

val prepareShapes : Types.typeCheckEnv -> shapes

val rewriteProgram :
  ?isCompiled:(string -> bool) ->
  ?probe:bool ->
  shapes ->
  Types.typeCheckEnv ->
  AST.semanticType ->
  CheckedAST.program ->
  CheckedAST.program

val rewriteDiagnosticRenderers :
  ?isCompiled:(string -> bool) ->
  shapes ->
  Types.typeCheckEnv ->
  CheckedAST.program ->
  CheckedAST.program
