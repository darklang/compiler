(*
   Function annotations may introduce type parameters without listing them
   after the function name. Keep their first-seen order for positional calls.
   The success payload does not exist for these constructors.
   TNever keeps the type precise while the runtime reports the failed unwrap.
   Check annotated, nongeneric functions and sequential values directly from
   WrittenTypes. The production entry point is switched only after declaration
   catalogs, recursion, matches, and generic checking are included.
*)
(*
   Resolve the type syntax while retaining the compiler's nominal registry as
   the authority for custom names. No source AST type is constructed here.
   Equality and dictionary keys use the field layout, even when source record
   declarations have different names. Keep ordinary assignments nominal.
   Predeclare annotated functions before checking bodies, so calls use stable
   identities regardless of source order. The nominal registry will replace
   the restricted resolver as type declarations are brought into this path.
*)
(* WrittenChecking.ml - Construct checked source from validated interpreter syntax. *)
(* Declarations retained by a checked source batch for separately checked
   source units. The representation stays inside this direct checker. *)
[@@@warning "-4"]

type environment = WrittenDeclarations.environment

let includeAllocatedFunctions = WrittenDeclarations.includeAllocatedFunctions
let contractTypes = WrittenDeclarations.contractTypes
let packageLocations = WrittenDeclarations.packageLocations
let rememberUnavailableDeclarations = WrittenDeclarations.rememberUnavailableDeclarations
let withoutDeclarations = WrittenDeclarations.withoutDeclarations
let declareDarkInternals = WrittenDeclarations.declareDarkInternals

let checkExpression owner globals locals symbols expected expression =
  let globals =
    {
      globals with
      WrittenTypeSupport.freeNames =
        StringOrder.Set.of_list
          (List.filter
             (fun name ->
               not
                 (StringOrder.Map.mem name locals
                 || StringOrder.Set.mem name
                      globals.WrittenTypeSupport.itemNames))
             (WrittenLetSupport.freeNames expression));
    }
  in
  Result.bind
    (WrittenExpressions.checkExpression globals locals
       (WrittenCheckingState.create owner symbols)
       expected expression)
    (fun (typ, expression, state) ->
      Result.map
        (fun state -> (typ, expression, state))
        (Result.bind
           (Result.bind
              (WrittenCheckingState.defaultIntegers state)
              WrittenCheckingState.defaultOperands)
           WrittenCheckingState.validateTraits))
  |> Result.map (fun (typ, expression, state) ->
      let expression =
        match globals.WrittenTypeSupport.returnBoundary with
        | Some (target, returned) ->
            WrittenCheckingState.returnScope target returned expression state
        | None -> expression
      in
      ( WrittenCheckingState.resolve state typ,
        WrittenCheckingState.resolveExpression state expression,
        WrittenCheckingState.symbols state ))

(* This first checking slice accepts one closed entry expression. It provides
   a direct WrittenTypes-to-CheckedAST path while declaration checking grows. *)
let checkClosedProgram validated =
  Result.bind (WrittenSource.items validated) (function
    | [ WrittenSource.Expression ([], expression) ] ->
        Result.map
          (fun (typ, expression, symbols) ->
            ( typ,
              CheckedAST.programFromCheckedParts
                (symbols, [ CheckedAST.Expression expression ]) ))
          (checkExpression WrittenCheckingState.Entry
             WrittenTypeSupport.emptyGlobals StringOrder.Map.empty
             (CheckedAST.emptySymbols ())
             None expression)
    | _ -> Error "Closed checking requires a single unscoped entry expression")

let checkItems ?savedMethods ?savedBounds base allowInternal requireEntry items =
  WrittenDeclarations.checkItems ~optional:StringOrder.Set.empty ?savedMethods
    ?savedBounds checkExpression base allowInternal requireEntry items
  |> Result.map (fun (typ, program, env, _) ->
         let graph = WrittenDeclarations.dependencies program in
         (typ, WrittenDeclarations.attachRecursiveGroups graph program, env))

let checkSimpleProgram requireEntry validated =
  Result.map
    (fun (typ, program, _) -> (typ, program))
    (Result.bind
       (WrittenSource.items validated)
       (checkItems None false requireEntry))

let sourceItems units =
  Result.map List.concat (ResultList.traverse WrittenSource.items units)

let checkSourceUnitsWithBase ?savedMethods ?savedBounds base allowInternal
    requireEntry units =
  Result.bind (sourceItems units)
    (checkItems ?savedMethods ?savedBounds base allowInternal requireEntry)

let checkImports ~optional units =
  (* Some library bodies are replaced during specialization. The native test
     raiser executes its checked body and supplies the proof for its wrappers. *)
  let useNonReturningBody = String.equal "Darklang.Stdlib.Test.__raiseRuntimeError" in
  Result.bind (sourceItems units)
    (WrittenDeclarations.checkItems ~optional ~useNonReturningBody
       checkExpression None true false)
  |> Result.map (fun (_, program, env, missing) -> (program, env, missing))

let checkSourceUnits allowInternal requireEntry units =
  Result.map
    (fun (typ, program, _) -> (typ, program))
    (checkSourceUnitsWithBase None allowInternal requireEntry units)

(* Publish the checked declarations to the later compiler passes. This reads
   the completed checked program; source checking has already finished. *)
let typeCheckEnvironment = WrittenEnvironment.typeCheckEnvironment
