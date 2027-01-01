(* ScheduleOwnershipVariants.ml - Drive verified ownership specialization to a bounded fixed point. *)
[@@@warning "-4"]

module O = OwnedIR
module H = HIR
module S = SelectOwnershipVariants
module G = InferOwnedFunctionGroups
module M = MaterializeOwnershipVariants
module F = FunctionIdMap
module FS = SpecializationIdentity.FunctionSet

let ( let* ) = Result.bind

type limits = {
  maxIterations : int;
  maxGeneratedGroups : int;
  maxRewrittenCalls : int;
}

let defaultLimits =
  { maxIterations = 32; maxGeneratedGroups = 256; maxRewrittenCalls = 4096 }

type iteration = {
  number : int;
  addedCalls : O.callSiteIdentity list;
  generatedGroups : int;
}

type ('leaf, 'id) plan = {
  materialization : ('leaf, 'id) M.plan;
  iterations : iteration list;
}

let materialization plan = plan.materialization
let functions plan = M.functions plan.materialization
let hirContracts plan source = M.hirContracts plan.materialization source
let iterations plan = plan.iterations

let rec calls (block : ('leaf, 'id) O.block) =
  List.concat_map
    (function
      | O.Evaluate (H.Call call) -> [ call ]
      | O.Evaluate (H.Branch (_, _, yes, no)) ->
          let yes = calls yes in
          let no = calls no in
          yes @ no
      | O.Evaluate (H.Leaf _ | H.ScalarBinding _) | O.Dup _ | O.Drop _ -> [])
    block.O.body.H.operations

let compareFunction first second =
  AST.compareFunctionId first second

module SiteOrder = struct
  type t = O.callSiteIdentity

  let compare (first : t) (second : t) =
    let result = compareFunction first.O.caller second.O.caller in
    if result <> 0 then result
    else
      let (H.ValueId first) = first.O.result in
      let (H.ValueId second) = second.O.result in
      Int.compare first second
end

module Sites = Map.Make (SiteOrder)

let originalCalls definitions =
  Sites.of_list
    (List.concat_map
       (fun (definition : ('leaf, 'id) O.functionDef) ->
         List.map
           (fun (call : H.functionCall) ->
             ( {
                 O.caller = definition.O.definition.H.id;
                 result = call.H.result.H.id;
               },
               call ))
           (calls definition.O.definition.H.body))
       definitions)

let refinableUniqueArguments (established : O.callSignature) uniqueArguments =
  List.mapi
    (fun index ownership ->
      match ownership with
      | O.ConsumedCallParameter when O.IntSet.mem index uniqueArguments ->
          Some index
      | O.UnmanagedCallParameter | O.BorrowedCallParameter
      | O.ConsumedCallParameter | O.UniqueCallParameter ->
          None)
    established.O.parameters
  |> List.filter_map Fun.id |> O.IntSet.of_list

module Make (Identity : O.Identity) = struct
  module Ownership = O.Make (Identity)
  module Verify = VerifyOwnership.Make (Identity)
  module Inference = G.Make (Identity)
  module Verification = VerifyOwnedHIR.Make (Identity)
  module Materialize = M.Make (Identity)
  module Selector = S.Make (Identity)

  type schedulingError =
    | InvalidLimits of limits
    | InvalidFunctionBoundary of AST.functionId * Ownership.verificationError
    | InferenceFailed of Inference.inferenceError
    | CatalogFailed of S.selectionError
    | AnalysisFailed of Verification.verificationError
    | SelectionFailed of O.callSiteIdentity * S.selectionError
    | MaterializationFailed of Materialize.materializationError
    | IterationLimitExceeded of int
    | GeneratedGroupLimitExceeded of int
    | RewrittenCallLimitExceeded of int
    | MissingOriginalCall of O.callSiteIdentity

  let ownershipSemantics plan source =
    Materialize.ownershipSemantics plan.materialization source

  let validateLimits limits =
    if
      limits.maxIterations <= 0
      || limits.maxGeneratedGroups < 0
      || limits.maxRewrittenCalls < 0
    then Error (InvalidLimits limits)
    else Ok ()

  let withInternalOwnership (semantics : 'leaf Ownership.semantics) definitions
      =
    let* registry =
      List.fold_left
        (fun result (definition : ('leaf, Identity.t) O.functionDef) ->
          let* registry = result in
          let* boundary =
            Verify.callSignatureOfFunction definition.O.ownership
            |> Result.map_error (fun error ->
                InvalidFunctionBoundary (definition.O.definition.H.id, error))
          in
          Ok (F.add definition.O.definition.H.id boundary registry))
        (Ok F.empty) definitions
    in
    Ok
      {
        semantics with
        Ownership.callOwnership =
          (fun call ->
            match F.tryFind call.H.target registry with
            | Some boundary -> Some boundary
            | None -> semantics.Ownership.callOwnership call);
      }

  (*
   Only calls in original functions to original functions are scheduling
   roots; recursive edges remain atomic inside their selected SCC clone.
*)
  let scheduleWithLimits recordTiming limits reservedFunctions original =
    let { Materialize.semantics; definitions; _ } = original in
    let measure name operation =
      let start = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6 in
      let result = operation () in
      let elapsed =
        (Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e6) -. start
      in
      Option.iter (fun record -> record name elapsed) recordTiming;
      result
    in
    let* programSemantics =
      measure "Ownership detail: Scheduling registry construction" (fun () ->
          withInternalOwnership semantics definitions)
    in
    let* prepared =
      measure "Ownership detail: Candidate SCC discovery" (fun () ->
          Materialize.prepare original)
      |> Result.map_error (fun error ->
          InferenceFailed (Inference.FunctionGroupingFailed error))
    in
    let program = Inference.index prepared.Materialize.discovered in
    let originalIds =
      FS.of_list
        (List.map
           (fun (definition : ('leaf, Identity.t) O.functionDef) ->
             definition.O.definition.H.id)
           definitions)
    in
    let definitionsById =
      F.ofList
        (List.map
           (fun (definition : ('leaf, Identity.t) O.functionDef) ->
             (definition.O.definition.H.id, definition))
           definitions)
    in
    let sourceCalls = originalCalls definitions in
    let resolveDemand (fact : O.callSiteFacts) =
      let uniqueArguments =
        refinableUniqueArguments fact.O.established fact.O.uniqueArguments
      in
      let target =
        match F.tryFind fact.O.call.H.target definitionsById with
        | Some definition -> definition.O.definition.H.name
        | None -> Crash.crash "Filtered original call target has no definition"
      in
      let* group =
        Inference.inferDemandWithTrace recordTiming programSemantics program
          fact.O.call.H.target uniqueArguments
        |> Result.map_error (fun error -> InferenceFailed error)
      in
      match group with
      | None -> Ok None
      | Some group -> (
          let* catalog =
            measure "Ownership detail: Candidate catalog construction"
              (fun () -> S.create [ group ])
            |> Result.map_error (fun error -> CatalogFailed error)
          in
          let* selection =
            Selector.select catalog
              {
                S.target;
                established = fact.O.established;
                uniqueArguments = fact.O.uniqueArguments;
              }
            |> Result.map_error (fun error ->
                SelectionFailed (O.callSiteIdentity fact, error))
          in
          match selection with
          | S.EstablishedBoundary _ -> Ok None
          | S.InferredVariant selected
            when S.selectedCallSignature selected = fact.O.established ->
              Ok None
          | S.InferredVariant _ -> Ok (Some selection))
    in
    let rec loop number requests history changedCallers =
      if number > limits.maxIterations then
        Error (IterationLimitExceeded limits.maxIterations)
      else
        let orderedRequests = List.map snd (Sites.bindings requests) in
        let* materialized =
          measure "Ownership detail: Scheduling materialization round"
            (fun () ->
              Materialize.materializePrepared prepared reservedFunctions
                orderedRequests)
          |> Result.map_error (fun error -> MaterializationFailed error)
        in
        let groupCount = List.length (M.groups materialized) in
        let rewriteCount = List.length (M.rewrites materialized) in
        if groupCount > limits.maxGeneratedGroups then
          Error (GeneratedGroupLimitExceeded limits.maxGeneratedGroups)
        else if rewriteCount > limits.maxRewrittenCalls then
          Error (RewrittenCallLimitExceeded limits.maxRewrittenCalls)
        else
          (* Only callers rewritten in the previous round can expose new sites. *)
          let* facts =
            measure "Ownership detail: Scheduling program analysis round"
              (fun () ->
                let currentSemantics =
                  Materialize.ownershipSemantics materialized programSemantics
                in
                List.fold_left
                  (fun result (definition : ('leaf, Identity.t) O.functionDef)
                     ->
                    let* acc = result in
                    if FS.mem definition.O.definition.H.id changedCallers then
                      let* facts =
                        Verify.analyzeFunction currentSemantics definition
                        |> Result.map_error (fun error ->
                            AnalysisFailed
                              (Verification.OwnershipVerificationFailed error))
                      in
                      Ok (List.rev_append facts acc)
                    else Ok acc)
                  (Ok []) (M.originals materialized))
          in
          let* additions =
            measure "Ownership detail: Scheduling call selection round"
              (fun () ->
                let selectedFacts =
                  List.filter
                    (fun (fact : O.callSiteFacts) ->
                      FS.mem fact.O.caller originalIds
                      && FS.mem fact.O.call.H.target originalIds
                      && (not
                            (G.isInternalRecursiveCall program fact.O.caller
                               fact.O.call.H.target))
                      && not (Sites.mem (O.callSiteIdentity fact) requests))
                    facts
                  |> List.sort (fun first second ->
                      SiteOrder.compare (O.callSiteIdentity first)
                        (O.callSiteIdentity second))
                in
                List.fold_left
                  (fun result (fact : O.callSiteFacts) ->
                    let* additions = result in
                    let* resolution = resolveDemand fact in
                    match resolution with
                    | None -> Ok additions
                    | Some selection -> (
                        let site = O.callSiteIdentity fact in
                        match Sites.find_opt site sourceCalls with
                        | None -> Error (MissingOriginalCall site)
                        | Some original ->
                            let request : Identity.t M.request =
                              {
                                M.caller = fact.O.caller;
                                call = original;
                                selection;
                              }
                            in
                            Ok (request :: additions)))
                  (Ok []) selectedFacts)
          in
          let additions = List.rev additions in
          if additions = [] then
            Ok { materialization = materialized; iterations = List.rev history }
          else
            let next =
              List.fold_left
                (fun state (request : Identity.t M.request) ->
                  Sites.add
                    {
                      O.caller = request.M.caller;
                      result = request.M.call.H.result.H.id;
                    }
                    request state)
                requests additions
            in
            let iteration =
              {
                number;
                addedCalls =
                  List.map
                    (fun (request : Identity.t M.request) ->
                      {
                        O.caller = request.M.caller;
                        result = request.M.call.H.result.H.id;
                      })
                    additions;
                generatedGroups = groupCount;
              }
            in
            loop (number + 1) next (iteration :: history)
              (FS.of_list
                 (List.map
                    (fun (request : Identity.t M.request) -> request.M.caller)
                    additions))
    in
    loop 1 Sites.empty [] originalIds

  let scheduleVerified recordTiming limits reservedSymbols original =
    let* () = validateLimits limits in
    scheduleWithLimits recordTiming limits reservedSymbols original

  let schedule limits hir semantics reservedSymbols definitions =
    let* () = validateLimits limits in
    let* original =
      Materialize.verifyOriginal hir semantics definitions
      |> Result.map_error (fun error ->
          MaterializationFailed (Materialize.InvalidOriginalProgram error))
    in
    scheduleWithLimits None limits reservedSymbols original
end
