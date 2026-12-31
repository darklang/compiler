(* Declared full and partial applications from WrittenCallSupport.ml. *)
open WrittenTypeSupport
module WT = WrittenTypes
module C = CheckedAST
module M = StringOrder.Map

type literalChecker =
  AST.semanticType option ->
  WrittenCheckingState.t ->
  AST.semanticType ->
  C.expr ->
  (checkedExpression, string) result

let bind = Result.bind
let map = Result.map

let rec take count list =
  if count = 0 then []
  else
    match list with
    | head :: tail -> head :: take (count - 1) tail
    | [] -> Crash.crash "Function prefix exceeds its argument count"

let rec drop count list =
  if count = 0 then list
  else
    match list with
    | _ :: tail -> drop (count - 1) tail
    | [] -> Crash.crash "Function prefix exceeds its argument count"

(* Allocate every callee parameter, including parameters absent from its value
   signature. The shared state keeps partial-call variables connected to later
   uses and gives separate applications independent identities. *)
let[@warning "-4"] instantiateSignature (signature : functionSignature) symbols
    =
  if signature.typeParams = [] then (signature, symbols)
  else
    let variables, symbols =
      WrittenCheckingState.freshenType StringOrder.Set.empty
        (AST.TTuple (List.map (fun name -> AST.TVar name) signature.typeParams))
        symbols
    in
    let variables =
      match variables with
      | AST.TTuple variables -> variables
      | _ -> Crash.crash "Freshening changed the signature parameter tuple"
    in
    let substitution =
      M.of_list (List.combine signature.typeParams variables)
    in
    let apply = Types.applySubst substitution in
    let typeParams =
      List.map
        (function
          | AST.TInferenceVar (_, name) -> name
          | _ -> Crash.crash "Callee parameter was not freshened")
        variables
    in
    ( {
        signature with
        typeParams;
        parameters = List.map apply signature.parameters;
        return = apply signature.return;
        bounds =
          List.map
            (fun (name, args) -> (name, List.map apply args))
            signature.bounds;
      },
      symbols )

(* A bare fraction defaults to Float64 only after contextual inference. *)
let[@warning "-4"] rec isUnsuffixedFraction = function
  | WT.EFloat _ -> true
  | WT.EInfix
      ( _,
        ( _,
          WT.InfixFnCall
            ( WT.ArithmeticPlus | WT.ArithmeticMinus | WT.ArithmeticMultiply
            | WT.ArithmeticDivide | WT.ArithmeticPower ) ),
        left,
        right ) ->
      isUnsuffixedFraction left && isUnsuffixedFraction right
  | _ -> false

let makeCall id types args =
  if types = [] then C.Call (id, args)
  else C.TypeApp (id, C.checkedTypeArgs types, args)

(* `p.method` names a method with `p` bound as its first argument: a lambda
   taking the rest. *)
let buildPartial id types remaining return arguments symbols =
  let captures, symbols =
    List.fold_left
      (fun (reversed, symbols) (index, argument) ->
        let id, symbols =
          WrittenCheckingState.allocateBinding
            ("__partial_capture_" ^ string_of_int index)
            symbols
        in
        ((id, argument) :: reversed, symbols))
      ([], symbols)
      (List.mapi (fun index argument -> (index, argument)) arguments)
  in
  let captures = List.rev captures in
  let parameters, symbols =
    List.fold_left
      (fun (reversed, symbols) (index, typ) ->
        let id, symbols =
          WrittenCheckingState.allocateBinding
            ("__partial_arg_" ^ string_of_int index)
            symbols
        in
        let parameter : C.lambdaParameter =
          { C.pattern = C.LPVariable id; typ = C.checkedType typ }
        in
        ((id, parameter) :: reversed, symbols))
      ([], symbols)
      (List.mapi (fun index typ -> (index, typ)) remaining)
  in
  let parameters = List.rev parameters in
  let body =
    makeCall id types
      (NonEmptyList.fromList
         (List.map (fun (id, _) -> C.Local id) captures
         @ List.map (fun (id, _) -> C.Local id) parameters))
  in
  let lambda =
    C.Lambda
      ( NonEmptyList.fromList (List.map snd parameters),
        Some (C.checkedType return),
        body )
  in
  ( List.fold_right
      (fun (id, argument) body -> C.Let (C.LPVariable id, argument, body))
      captures lambda,
    symbols )

(* Dark has no partial application: the supplied arguments run, in order, and
   then the call raises. *)
let tooFewArguments name expected typ arguments =
  List.fold_right
    (fun argument rest -> C.Sequence (argument, rest))
    arguments
    (raiseAsFunction
       (tooFewArgumentsForFn name expected (List.length arguments))
       typ)

(* A later use can fix a partial's remaining type arguments. Concrete bounds
   are checked now; the retained TypeApp checks every bound at specialization. *)
let checkPartialBounds (globals : globals) symbols
    (signature : functionSignature) types =
  let substitution = M.of_list (List.combine signature.typeParams types) in
  List.fold_left
    (fun result (name, args) ->
      bind result (fun () ->
          let args =
            List.map
              (fun typ ->
                WrittenCheckingState.resolve symbols
                  (Types.applySubst substitution typ))
              args
          in
          let variables =
            List.fold_left
              (fun acc typ -> Types.collectTypeVarsInType typ acc)
              [] args
          in
          if List.exists Unification.isInferenceVar variables then Ok ()
          else
            TraitResolution.check
              (C.traitCatalog (WrittenCheckingState.symbols symbols))
              globals.bounds (name, args)))
    (Ok ()) signature.bounds

let[@warning "-4"] checkNamed ?(receiverValue = false) checkExpression
    checkedLiteral globals locals symbols expected range
    (name : WT.qualifiedFnIdentifier) typeArgs args =
  let check symbols expected expr =
    checkExpression globals locals symbols expected expr
  in
  let qualified = qualifiedFnName name in
  let spelling = String.concat "." qualified in
  let calledName = Option.value (functionName globals qualified) ~default:spelling in
  let typeArity expected =
    Error (Types.formatTypeArgumentArityError calledName expected (List.length typeArgs))
  in
  match resolveFunction globals (qualifiedFnName name) with
  | None ->
      Error
        ("Unknown function '" ^ String.concat "." (qualifiedFnName name) ^ "'")
  | Some signature
    when typeArgs <> [] && not signature.allowsExplicitTypeArgs ->
      typeArity 0
  | Some signature
    when args = [] && typeArgs <> [] && signature.parameters <> [] ->
      bind
        (ResultList.traverse
           (resolveWrittenType globals.internalAccess globals.types
              globals.modulePath globals.typeParams)
           typeArgs)
        (fun types ->
          if List.length types <> List.length signature.typeParams then
            typeArity (List.length signature.typeParams)
          else
            let subst = M.of_list (List.combine signature.typeParams types) in
            let typ =
              Types.applySubst subst
                (AST.TFunction (signature.parameters, signature.return))
            in
            checkedLiteral expected symbols typ
              (C.GenericFuncRef
                 (signature.id, C.checkedTypeArgs types, C.checkedType typ)))
  | Some signature ->
      let checkedSymbols = WrittenCheckingState.symbols symbols in
      let signature =
        match C.functionName signature.id checkedSymbols with
        | None -> signature
        | Some name ->
            let bounds =
              TraitResolution.unsavedBounds
                (C.traitCatalog checkedSymbols)
                name signature.bounds
            in
            { signature with bounds }
      in
      let signature, symbols = instantiateSignature signature symbols in
      let parameterLabel index =
        calledName ^ "'s "
        ^ ordinal (index + 1)
        ^ " parameter"
        ^ Option.fold ~none:""
            ~some:(fun name -> " `" ^ name ^ "`")
            (List.nth_opt signature.parameterNames index)
      in
      let argumentMismatch index wanted actual value =
        parameterLabel index ^ " expects " ^ typeText wanted ^ ", but got "
        ^ typeText actual ^ value
        ^
        if wanted = AST.TString && actual <> AST.TString then
          ". Try wrapping it with `Stdlib.display`."
        else ""
      in
      let normalizedArgs =
        match (signature.parameters, args) with
        | [], [ WT.EUnit _ ] -> []
        | [ AST.TUnit ], [] -> [ WT.EUnit range ]
        | _ -> args
      in
      let isStdlibEquality =
        match calledName with
        | "Darklang.Stdlib.equals" | "Darklang.Stdlib.notEquals" -> true
        | _ -> false
      in
      let isDictKeyOperation =
        match (qualifiedFnName name, signature.parameters) with
        | "Stdlib" :: "Dict" :: _, AST.TDict (keyType, _) :: parameterType :: _
          ->
            parameterType = keyType
        | _ -> false
      in
      if
        typeArgs <> []
        && List.length typeArgs <> List.length signature.typeParams
      then
        typeArity (List.length signature.typeParams)
      else if List.length normalizedArgs > List.length signature.parameters then
        Error
          (Types.formatValueArgumentArityError calledName
             (List.length signature.parameters) (List.length normalizedArgs))
      else
        let suppliedParameters =
          take (List.length normalizedArgs) signature.parameters
        and remainingParameters =
          drop (List.length normalizedArgs) signature.parameters
        in
        let applicationReturn =
          match remainingParameters with
          | [] -> signature.return
          | remaining -> AST.TFunction (remaining, signature.return)
        in
        let nonReturning =
          remainingParameters = []
          && Option.is_none signature.traitMethod
          && SpecializationIdentity.FunctionSet.mem signature.id
               globals.nonReturningFunctions
        in
        let explicitArgs =
          ResultList.traverse
            (resolveWrittenType globals.internalAccess globals.types
               globals.modulePath globals.typeParams)
            typeArgs
        in
        let lookaheadTypeArgs, symbols =
          if signature.typeParams = [] then (None, symbols)
          else
            (* Keep the state that owns lookahead's fresh variables. Reusing
               their ordinals in the real pass aliases unrelated constraints. *)
            let pairs, symbols =
              List.fold_left
                (fun (pairs, symbols) (arg, typ) ->
                  match arg with
                  | WT.ELambda _ -> (pairs, symbols)
                  | _ -> (
                      match check symbols None arg with
                      | Ok (actual, _, symbols) ->
                          ((arg, typ, actual) :: pairs, symbols)
                      | Error _ -> (pairs, symbols)))
                ([], symbols)
                (List.combine normalizedArgs suppliedParameters)
            in
            let inferred =
              let infer pairs =
                Unification.inferTypeArgs signature.typeParams
                  (List.map (fun (_, typ, _) -> typ) pairs)
                  (List.map (fun (_, _, actual) -> actual) pairs)
                  (Some applicationReturn) expected
              in
              let pairs = List.rev pairs in
              match pairs with
              | [] -> None
              | _ -> (
                  match infer pairs with
                  | Ok _ as result -> Result.to_option result
                  | Error _ ->
                      let fixed =
                        List.filter
                          (fun (arg, _, actual) ->
                            actual <> AST.TFloat64
                            || not (isUnsuffixedFraction arg))
                          pairs
                      in
                      if List.length fixed = List.length pairs then None
                      else Result.to_option (infer fixed))
            in
            (inferred, symbols)
        in
        let rec checkArgs ~diagnoseFromPrefix givenTypeArgs symbols reversed remaining =
          match remaining with
          | [] -> Ok (List.rev reversed, symbols)
          | (arg, parameterType) :: tail ->
              let prefix = List.rev_map fst reversed in
              let symbols =
                if diagnoseFromPrefix then
                  WrittenCheckingState.defaultRelatedIntegers prefix symbols
                else symbols
              in
              let structuralDictKey =
                isDictKeyOperation
                && List.length reversed = 1
                &&
                match reversed with
                | (AST.TDict (AST.TRecord _, _), _) :: _ -> true
                | _ -> false
              in
              let argumentExpected =
                if isStdlibEquality || structuralDictKey then None
                else if signature.typeParams = [] then Some parameterType
                else if givenTypeArgs <> [] then
                  Some
                    (Types.applySubst
                       (M.of_list
                          (List.combine signature.typeParams givenTypeArgs))
                       parameterType)
                else
                  let prefix =
                    if diagnoseFromPrefix then
                      List.map (WrittenCheckingState.resolve symbols) prefix
                    else prefix
                  in
                  let inferredPrefix =
                    Unification.inferTypeArgs signature.typeParams
                      (take (List.length prefix) signature.parameters)
                      prefix (Some applicationReturn) expected
                  in
                  let inferred =
                    let lookahead =
                      if diagnoseFromPrefix then None else lookaheadTypeArgs
                    in
                    match (inferredPrefix, lookahead) with
                    | Ok prefix, Some later ->
                        Some
                          (List.map2
                             (fun first second ->
                               if Unification.containsTVar first then second
                               else first)
                             prefix later)
                    | Ok prefix, None -> Some prefix
                    | Error _, Some later -> Some later
                    | Error _, None -> None
                  in
                  Option.map
                    (fun args ->
                      Types.applySubst
                        (M.of_list (List.combine signature.typeParams args))
                        parameterType)
                    inferred
              in
              let index = List.length reversed in
              let argumentGlobals =
                match (arg, List.nth_opt signature.parameterNames index) with
                | WT.ELambda _, Some parameter ->
                    {
                      globals with
                      lambdaParameter = Some (calledName, index, parameter);
                    }
                | _ -> globals
              in
              let checked =
                let check = checkExpression argumentGlobals locals in
                let checked = check symbols argumentExpected arg in
                match (arg, argumentExpected) with
                | WT.ELambda _, Some (AST.TFunction _) -> checked
                | _ ->
                    explainMismatch check symbols argumentExpected arg checked
                      (argumentMismatch index)
              in
              match checked with
              | Error error -> Error (index, error)
              | Ok (typ, arg, symbols) ->
                  checkArgs ~diagnoseFromPrefix givenTypeArgs symbols
                    ((typ, arg) :: reversed) tail
        in
        let checkArguments givenTypeArgs =
          let args = List.combine normalizedArgs suppliedParameters in
          match checkArgs ~diagnoseFromPrefix:false givenTypeArgs symbols [] args with
          | Ok _ as result -> result
          | Error (index, _) as original ->
              (* The result or a later argument can supply context for an earlier
                 one. On failure, let a checked prefix establish the types before
                 blaming its arguments for a conflict introduced later. *)
              if Option.is_none lookaheadTypeArgs || givenTypeArgs <> [] then
                original
              else
                match checkArgs ~diagnoseFromPrefix:true givenTypeArgs symbols [] args with
                | Error (later, _) as result when later > index -> result
                | Ok _ | Error _ -> original
        in
        bind explicitArgs (fun givenTypeArgs ->
            if
              givenTypeArgs <> []
              && List.length givenTypeArgs <> List.length signature.typeParams
            then
              typeArity (List.length signature.typeParams)
            else
              bind
                (Result.map_error snd (checkArguments givenTypeArgs))
                (fun (checkedArgs, symbols) ->
                  let checkedArgs, symbols =
                    match checkedArgs with
                    | [ (leftType, left); (rightType, right) ] when isStdlibEquality ->
                        let symbols =
                          constrainEqualityIntegers leftType rightType symbols
                        in
                        ( [
                            (WrittenCheckingState.resolve symbols leftType, left);
                            (WrittenCheckingState.resolve symbols rightType, right);
                          ],
                          symbols )
                    | _ -> (checkedArgs, symbols)
                  in
                  match firstAbortingOperand checkedArgs with
                  | Some abort ->
                      checkedLiteral expected symbols AST.TNever abort
                  | None ->
                      let mixedCharString =
                        match List.map fst checkedArgs with
                        | [ AST.TChar; AST.TString ]
                        | [ AST.TString; AST.TChar ] ->
                            true
                        | _ -> false
                      in
                      let inferenceTypes =
                        match List.map fst checkedArgs with
                        | first :: second :: rest
                          when isStdlibEquality
                               && structuralEqualityCompatible globals first
                                    second ->
                            first :: first :: rest
                        | (AST.TDict (keyType, _) as dictType) :: second :: rest
                          when isDictKeyOperation
                               && structuralEqualityCompatible globals keyType
                                    second ->
                            dictType :: keyType :: rest
                        | types -> types
                      in
                      let equalityError =
                        match checkedArgs with
                        | [ (left, _); (right, _) ]
                          when isStdlibEquality && not (structuralEqualityCompatible globals left right) ->
                            Some
                              (if mixedCharString then "Cannot compare Char and String"
                               else
                                 "Cannot perform equality check on " ^ typeText left
                                 ^ " and " ^ typeText right)
                        | _ -> None
                      in
                      let inferred =
                        match equalityError with
                        | Some error -> Error error
                        | None when signature.typeParams = [] -> Ok []
                        | None when givenTypeArgs <> [] -> Ok givenTypeArgs
                        | None ->
                          let infer expected =
                            Unification.inferTypeArgs signature.typeParams
                              suppliedParameters inferenceTypes
                              (Some applicationReturn) expected
                          in
                          match expected with
                          | Some typ
                            when nonReturning && Unification.containsTVar typ ->
                              infer None
                          | _ -> (
                              match infer expected with
                              | Error _ when nonReturning -> infer None
                              | result -> result)
                      in
                      let inferred =
                        bind inferred (fun types ->
                            let key =
                              match
                                ( functionName globals (qualifiedFnName name),
                                  types )
                              with
                              | ( Some "Darklang.Stdlib.List.__deduplicate",
                                  [ key ] ) ->
                                  Some key
                              | Some "Darklang.Stdlib.List.uniqueBy", [ _; key ]
                                ->
                                  Some key
                              | _ -> None
                            in
                            match key with
                            | None -> Ok types
                            | Some key ->
                                if
                                  WrittenTypeSupport.dictKeyAdmissibleType
                                    globals key
                                then Ok types
                                else
                                  Error
                                    ("Type " ^ typeText key
                                   ^ " cannot be used as a Dict key"))
                      in
                      bind inferred (fun inferredTypeArgs ->
                          let inferredTypeArgs =
                            WrittenTraitSupport.inferFromBounds globals
                              signature inferredTypeArgs
                          in
                          let inferredTypeArgs =
                            (* A polymorphic raising helper may have no context
                               for its result. Its caller never reads that result. *)
                            if nonReturning && signature.bounds = [] then
                              let inputs =
                                List.concat_map
                                  (fun typ -> Types.collectTypeVarsInType typ [])
                                  signature.parameters
                              in
                              List.map2
                                (fun param typ ->
                                  if
                                    typ = CheckingDiagnostics.inferenceVarForKey param
                                    && not (List.mem param inputs)
                                  then AST.TUnit
                                  else typ)
                                signature.typeParams inferredTypeArgs
                            else inferredTypeArgs
                          in
                          let bounds =
                            if remainingParameters <> [] then
                              Result.map
                                (fun () -> symbols)
                                (checkPartialBounds globals symbols signature
                                   inferredTypeArgs)
                            else
                              WrittenTraitSupport.checkSignatureBounds globals
                                symbols signature inferredTypeArgs
                          in
                          let explainTraitInference error =
                            match signature.traitMethod with
                            | Some (trait, methodName)
                              when givenTypeArgs = []
                                   && List.for_all (( = ) AST.TUnit) signature.parameters
                                   && List.exists Unification.containsTVar inferredTypeArgs
                                   && Text.contains error (" has no implementation of " ^ trait ^ ".") ->
                                let trait =
                                  match List.rev (String.split_on_char '.' trait) with
                                  | name :: _ -> name
                                  | [] -> trait
                                in
                                let methodName = trait ^ "." ^ methodName in
                                methodName ^ " has no argument to read a type from. "
                                ^ "Supply an explicit type, for example `"
                                ^ methodName ^ "<Int64>()`."
                            | _ -> error
                          in
                          bind (Result.map_error explainTraitInference bounds)
                            (fun symbols ->
                              let substitution =
                                M.of_list
                                  (List.combine signature.typeParams
                                     inferredTypeArgs)
                              in
                              let parameterTypes =
                                List.map
                                  (Types.applySubst substitution)
                                  suppliedParameters
                              and returnType =
                                Types.applySubst substitution applicationReturn
                              in
                              let pairs =
                                List.mapi
                                  (fun index pair -> (index, pair))
                                  (List.combine checkedArgs parameterTypes)
                              in
                              let mismatch =
                                List.find_opt
                                  (fun (index, ((typ, _), parameterType)) ->
                                    (not
                                       (((isStdlibEquality && index = 1)
                                        || (isDictKeyOperation && index = 1))
                                       && structuralEqualityCompatible globals
                                            parameterType typ))
                                    && Option.is_none
                                         (Unification.reconcileTypes None
                                            parameterType typ))
                                  pairs
                              in
                              match mismatch with
                              | Some (index, ((actual, value), wanted)) ->
                                  Error
                                    (argumentMismatch index wanted actual
                                       (diagnosticValue symbols value))
                              | None ->
                                  let converted =
                                    List.fold_left
                                      (fun state
                                           ( index,
                                             ((actualType, value), targetType)
                                           ) ->
                                        bind state (fun (reversed, symbols) ->
                                            if
                                              index = 1
                                              && (isStdlibEquality
                                                || isDictKeyOperation)
                                              && Option.is_none
                                                   (Unification.reconcileTypes
                                                      None targetType actualType)
                                              && structuralEqualityCompatible
                                                   globals targetType actualType
                                            then
                                              map
                                                (fun (value, symbols) ->
                                                  (value :: reversed, symbols))
                                                (convertStructuralRecord globals
                                                   targetType actualType value
                                                   symbols)
                                            else
                                              map
                                                (fun symbols ->
                                                  (value :: reversed, symbols))
                                                (WrittenCheckingState.constrain
                                                   targetType actualType symbols)))
                                      (Ok ([], symbols))
                                      pairs
                                  in
                                  bind converted (fun (reversed, symbols) ->
                                      let args =
                                        match List.rev reversed with
                                        | [] ->
                                            NonEmptyList.singleton C.UnitLiteral
                                        | args -> NonEmptyList.fromList args
                                      in
                                      let target =
                                        match signature.traitMethod with
                                        | None ->
                                            Ok
                                              ( signature.id,
                                                inferredTypeArgs,
                                                symbols )
                                        | Some (traitName, methodName) -> (
                                            match
                                              M.find_opt traitName
                                                globals.traits
                                            with
                                            | None ->
                                                Crash.crash
                                                  "Missing predeclared trait \
                                                   signature"
                                            | Some trait_ ->
                                                let traitArgs =
                                                  take
                                                    (List.length
                                                       trait_.traitParams)
                                                    inferredTypeArgs
                                                in
                                                if remainingParameters <> []
                                                then
                                                  Ok
                                                    ( signature.id,
                                                      inferredTypeArgs,
                                                      symbols )
                                                else if
                                                  List.exists
                                                    Unification.containsTVar
                                                    traitArgs
                                                then
                                                  if
                                                    HostedTraitCalls.isMarker
                                                      (String.concat "."
                                                         (qualifiedFnName name))
                                                  then
                                                    Ok
                                                      ( signature.id,
                                                        inferredTypeArgs,
                                                        symbols )
                                                  else
                                                    map
                                                      (fun symbols ->
                                                        ( signature.id,
                                                          inferredTypeArgs,
                                                          symbols ))
                                                      (WrittenCheckingState
                                                       .requireTrait
                                                         globals.bounds
                                                         (traitName, traitArgs)
                                                         symbols)
                                                else
                                                  map
                                                    (fun (id, args) ->
                                                      (id, args, symbols))
                                                    (let symbols = WrittenCheckingState.symbols symbols in
                                                     let dispatch =
                                                       Option.value
                                                         ~default:(traitName ^ "." ^ methodName)
                                                         (C.functionName signature.id symbols)
                                                     in
                                                     WrittenTraitSupport.selectNamedCall
                                                       symbols dispatch inferredTypeArgs))
                                      in
                                      bind (Result.map_error explainTraitInference target)
                                        (fun (id, typeArgs, symbols) ->
                                          let call, symbols =
                                            match remainingParameters with
                                            | [] ->
                                                ( makeCall id typeArgs args,
                                                  symbols )
                                            | remaining when receiverValue ->
                                                buildPartial id typeArgs
                                                  (List.map
                                                     (Types.applySubst
                                                        substitution)
                                                     remaining)
                                                  (Types.applySubst substitution
                                                     signature.return)
                                                  (NonEmptyList.toList args)
                                                  symbols
                                            | _ ->
                                                ( tooFewArguments
                                                    (Option.value
                                                       (functionName globals
                                                          (qualifiedFnName name))
                                                       ~default:
                                                         (String.concat "."
                                                            (qualifiedFnName
                                                               name)))
                                                    (List.length
                                                       signature.parameters)
                                                    (Types.applySubst
                                                       substitution
                                                       applicationReturn)
                                                    (NonEmptyList.toList args),
                                                  symbols )
                                          in
                                          checkedLiteral expected symbols
                                            (if nonReturning then AST.TNever
                                             else returnType)
                                            call))))))
