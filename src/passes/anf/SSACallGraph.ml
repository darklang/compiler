(* SSACallGraph.ml - Collect function references and launch-state reads on SSA blocks. *)
module F = SpecializationIdentity.FunctionSet
module S = SSAANF

let addReferences (func : S.functionDef) references =
  S.LabelMap.fold
    (fun _ (block : S.block) references ->
      let references =
        List.fold_left
          (fun references (_, operation) ->
            ANFEffects.addCExprFunctionReferences operation references)
          references block.S.operations
      in
      match block.S.terminator with
      | S.Return atom | S.Branch (atom, _, _) ->
          ANFEffects.addAtomFunctionReference atom references
      | S.Jump (_, args) ->
          List.fold_left
            (fun references atom ->
              ANFEffects.addAtomFunctionReference atom references)
            references args)
    func.S.blocks references

let build functions =
  List.fold_left
    (fun graph (func : S.functionDef) ->
      FunctionIdMap.add func.S.id (addReferences func F.empty) graph)
    FunctionIdMap.empty functions

let referencesFromFunctions functions =
  List.fold_left
    (fun references func -> addReferences func references)
    F.empty functions

let[@warning "-4"] readsExecutableState (func : S.functionDef) =
  S.LabelMap.exists
    (fun _ (block : S.block) ->
      List.exists
        (function
          | _, ANF.CliNative (ANF.ExecutableState, _) -> true | _ -> false)
        block.S.operations)
    func.S.blocks
