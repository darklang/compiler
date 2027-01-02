(* Destruction.mli - Prove inert destruction locally and through function scope contracts. *)
val hasInertDestruction : AST.semanticType -> bool

(* Also proves records and sums, given the field types of a record or of all
   of a sum's cases for the type arguments, or None when unknown. *)
val hasInertDestructionWith :
  (string -> AST.semanticType list -> AST.semanticType list option) ->
  AST.semanticType ->
  bool

type scopeDestruction = InertScope | UnprovenScope

type functionScopeContract = {
  localDestruction : scopeDestruction;
  calls : SpecializationIdentity.FunctionSet.t;
}

(* Return the inherited proofs together with the proven local scopes. *)
val extendInertFunctionScopes :
  SpecializationIdentity.FunctionSet.t ->
  AST.functionId StringOrder.Map.t ->
  functionScopeContract FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t

val inertFunctionScopes :
  AST.functionId StringOrder.Map.t ->
  functionScopeContract FunctionIdMap.t ->
  SpecializationIdentity.FunctionSet.t
