(* ANFDeadCodeElimination.ml - Collect references for planning before SSA conversion. *)
module F = SpecializationIdentity.FunctionSet

let rec addReferences references = function
  | ANF.Let (_, operation, body) ->
      addReferences
        (ANFEffects.addCExprFunctionReferences operation references)
        body
  | ANF.Return atom | ANF.Jump (_, atom) ->
      ANFEffects.addAtomFunctionReference atom references
  | ANF.Join (_, continuation, entry) ->
      addReferences (addReferences references continuation) entry
  | ANF.If (condition, yes, no) ->
      let references =
        ANFEffects.addAtomFunctionReference condition references
      in
      addReferences (addReferences references yes) no

let getCalledFunctions (func : ANF.functionDef) =
  addReferences F.empty func.ANF.body

let buildCallGraph funcs =
  FunctionIdMap.ofList
    (List.map
       (fun (func : ANF.functionDef) -> (func.ANF.id, getCalledFunctions func))
       funcs)
