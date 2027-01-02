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

(* Inline generated functions and local leaf predicates into the specialized
   functions [selected] accepts. *)
val inlineGeneratedInto :
  (AST.functionId -> bool) ->
  InliningCommon.inliningConfig ->
  SSAANF.functionDef FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list ->
  SSAANF.functionDef list
