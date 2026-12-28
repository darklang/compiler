(* CodegenProfile.mli - Collect opt-in ARM64 generation measurements. *)
type t

val create : unit -> t
val recordOp : t -> ARM64CodeGenTypes.lirOpExpansionRecorder
val recordFunction : t -> LIR.functionDef -> int64 -> int -> unit
val functions : t -> CompilerOptions.codegenFunctionMetric list
val operations : t -> CompilerOptions.codegenLirOpMetric list
