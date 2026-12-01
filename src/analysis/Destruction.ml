(* Destruction.ml - Prove inert destruction locally and through function scope contracts. *)
[@@@warning "-4"]

module S = SpecializationIdentity.FunctionSet

(*
   Structural proof that releasing a value cannot invoke user code. This is
   not an effect/purity claim about evaluating it. Nominal payloads and opaque
   closures require layout/capture evidence unavailable from the type alone.
*)
let hasInertDestructionWith nominalFields =
  let known = Hashtbl.create 64 in
  fun typ ->
    match Hashtbl.find_opt known typ with
    | Some result -> result
    | None ->
        (* Each nominal type is unfolded once per question: one already met,
           on this path or another, adds no new fields, and any unproven field
           fails the whole question. Types that grow as they recurse are cut
           off unproven. *)
        let met = Hashtbl.create 16 in
        let rec inert depth = function
          | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TUInt8
          | AST.TUInt16 | AST.TUInt32 | AST.TUInt64 | AST.TInt | AST.TInt128
          | AST.TUInt128 | AST.TBool | AST.TFloat64 | AST.TString | AST.TChar
          | AST.TBlob | AST.TUnit | AST.TDateTime | AST.TInternalRawPtr
          | AST.TNever ->
              true
          | AST.TList element -> inert depth element
          | AST.TTuple elements -> List.for_all (inert depth) elements
          | AST.TDict (key, value) -> inert depth key && inert depth value
          | (AST.TRecord (name, args) | AST.TSum (name, args)) as typ -> (
              Hashtbl.mem met typ
              || depth < 64
                 &&
                 (Hashtbl.replace met typ ();
                  match nominalFields name args with
                  | Some fields -> List.for_all (inert (depth + 1)) fields
                  | None -> false))
          | _ -> false
        in
        let result = inert 0 typ in
        Hashtbl.replace known typ result;
        result

let hasInertDestruction = hasInertDestructionWith (fun _ _ -> None)

type scopeDestruction = InertScope | UnprovenScope

type functionScopeContract = {
  localDestruction : scopeDestruction;
  calls : S.t;
}

(*
   These compiler primitives can perform effects, but neither owns a value
   whose destruction invokes user code. Unknown external calls remain unproven.
*)
let inertPrimitiveNames = [ "Builtin.printLine"; "Builtin.print" ]

(*
   Reject callers transitively from locally unproven scopes and unavailable
   callees. Safe recursive components are accepted without unfolding paths.
*)
let inertFunctionScopesWithBase known functionIds contracts =
  let names = S.of_seq (FunctionIdMap.keys contracts) in
  let inertPrimitives =
    List.filter_map
      (fun name -> StringOrder.Map.find_opt name functionIds)
      inertPrimitiveNames
    |> S.of_list
  in
  let primitives = S.diff (S.union known inertPrimitives) names in
  let unavailable calls = not (S.subset calls (S.union names primitives)) in
  let unproven =
    FunctionIdMap.toList contracts
    |> List.filter_map (fun (name, contract) ->
        match contract.localDestruction with
        | UnprovenScope -> Some name
        | InertScope when unavailable contract.calls -> Some name
        | InertScope -> None)
    |> S.of_list
  in
  let callers =
    FunctionIdMap.fold
      (fun callers name contract ->
        S.fold
          (fun target callers ->
            FunctionIdMap.change target
              (fun previous ->
                Some (S.add name (Option.value previous ~default:S.empty)))
              callers)
          contract.calls callers)
      FunctionIdMap.empty contracts
  in
  let rejected = CallGraphReachability.findReachable callers unproven in
  S.union primitives (S.diff names rejected)

let inertFunctionScopes functionIds contracts =
  inertFunctionScopesWithBase S.empty functionIds contracts
