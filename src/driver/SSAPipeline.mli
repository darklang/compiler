(* SSAPipeline.mli - Construct and optimize typed SSA for native compilation. *)
val stdlibInliningConfig : InliningCommon.inliningConfig

(* The elapsed callback supplies the caller-owned stopwatch's milliseconds. *)
val buildSSA :
  ?compiledApart:(AST.functionId -> bool) ->
  ?resultOutput:AST.functionId ->
  summarizeInitial:(SSAANF.functionDef list -> 'summary) ->
  int ->
  CompilerOptions.compilerOptions ->
  (unit -> float) ->
  AST_to_SSA.registries ->
  InliningCommon.inliningConfig ->
  SSAANF.functionDef FunctionIdMap.t ->
  AST.functionId StringOrder.Map.t ->
  SpecializationIdentity.FunctionSet.t ->
  SSAANF.functionDef list ->
  OwnedIR.callSignature FunctionIdMap.t ->
  bool ->
  CompilerOptions.passTimingRecorder option ->
  ( SSAANF.functionDef list
    * SSAANF.functionDef list
    * ANF.typeMap
    * 'summary
    * (SSAANF.functionDef list * OwnedIR.callSignature FunctionIdMap.t),
    string )
  result
