(* SSAInlining.mli - Inline eligible typed SSA functions at direct call sites. *)
val externalCandidates :
  InliningCommon.inliningConfig ->
  SSAANF.functionDef list ->
  SSAANF.functionDef FunctionIdMap.t

(* Add pre-ownership templates for tuple readers compiled with the program's
   dependencies. Keep functions with explicit ownership contracts opaque. *)
val addDependencyProjections :
  InliningCommon.inliningConfig ->
  OwnedIR.callSignature FunctionIdMap.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef FunctionIdMap.t ->
  SSAANF.functionDef FunctionIdMap.t

val inlineProgramWithExternalCandidatesAndExclusions :
  inlineTupleLoops:bool ->
  InliningCommon.inliningConfig ->
  SSAANF.functionDef FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list

(* Inline functions that exist only in SSA, such as a lambda body specialized
   for its known captures, into the functions [selected] accepts. *)
val inlineGeneratedInto :
  (AST.functionId -> bool) ->
  InliningCommon.inliningConfig ->
  SSAANF.functionDef FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
