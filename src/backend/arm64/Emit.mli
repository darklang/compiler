(* Emit.mli - ARM64 Emission (Encoding + Binary Generation)
   Resolves symbolic data labels into literal pools, encodes ARM64 instructions,
   and produces a platform-specific binary in a single pass. *)
type emitResult = { machineCode : ARM64.machineCode array; binary : bytes }

val emitBinary :
  Backend_Arm64_CodeGen.generatedProgram ->
  Platform.os ->
  bool ->
  (string -> float -> unit) option ->
  emitResult
