(* Immutable source-checking state: symbol allocation and flexible type constraints. *)
[@@@warning "-4"]

module M = StringOrder.Map
module S = StringOrder.Set
module B = CheckedAST.BindingIdMap

type owner = Function of AST.functionId | Value of string | Entry

type t = {
  symbols : CheckedAST.symbols;
  substitution : Types.substitution;
  flexible : S.t;
  variablePrefix : string;
  nextVariable : int;
  integers : (AST.semanticType * int64) list;
  negations : AST.semanticType list;
  traits : (TraitCatalog.obligation list * TraitCatalog.obligation) list;
  operators : (AST.binOp * AST.semanticType) list;
  earlyReturns : AST.bindingId list;
  functionValues : (AST.functionId * bool) B.t;
}

(* An unconstrained variable can survive into a specialization name.
   Qualify the local counter by its declaration, never the number of
   bindings checked in earlier declarations. *)
let create owner symbols =
  let scope =
    match owner with
    | Function id -> AST.functionIdString id
    | Value name -> "value." ^ name
    | Entry -> "entry"
  in
  {
    symbols;
    substitution = M.empty;
    flexible = S.empty;
    variablePrefix = "t$constraint_" ^ scope ^ "_";
    nextVariable = 0;
    integers = [];
    negations = [];
    traits = [];
    operators = [];
    earlyReturns = [];
    functionValues = B.empty;
  }

(* A let continuation may constrain the initializer during a speculative
   check. Keep its inference variables, but check bindings and obligations
   in source order using the original state. *)
let withInferredTypes ~from state =
  {
    state with
    substitution = from.substitution;
    flexible = from.flexible;
    nextVariable = from.nextVariable;
  }

let resolve state = Types.applySubst state.substitution

let isFlexible state = function
  | AST.TVar name | AST.TInferenceVar (_, name) -> S.mem name state.flexible
  | _ -> false

let markEarlyReturn target state =
  { state with earlyReturns = target :: state.earlyReturns }

let returnScope target typ body state =
  if
    List.exists
      (fun id -> AST.compareBindingId id target = 0)
      state.earlyReturns
  then
    CheckedAST.ReturnScope
      (target, CheckedAST.checkedType (resolve state typ), body)
  else body

(* Track declaration identity for immutable function aliases. This is diagnostic
   metadata only, so checking an alias never replaces its closure value. *)
let[@warning "-4"] functionValue value state =
  match value with
  | CheckedAST.FuncRef id | CheckedAST.GenericFuncRef (id, _, _) ->
      Some (id, false)
  | CheckedAST.Local binding -> B.find_opt binding state.functionValues
  | _ -> None

let bindFunctionValue binding ~explicitTypeArgs value state =
  match functionValue value state with
  | None -> state
  | Some (id, alreadyApplied) ->
      {
        state with
        functionValues =
          B.add binding
            (id, explicitTypeArgs || alreadyApplied)
            state.functionValues;
      }

let symbols state = state.symbols

let resolveExpression state =
  TypeSubstitution.applySubstToExpr (M.map (resolve state) state.substitution)

(* Unknown operands carry an operator requirement, rather than choosing a
   numeric representation. Later unification must satisfy that requirement. *)
let validateOperator operation = function
  | AST.TVar _ | AST.TInferenceVar _ | AST.TNever -> Ok ()
  | typ ->
      let integer =
        List.mem typ
          [
            AST.TInt;
            AST.TInt8;
            AST.TInt16;
            AST.TInt32;
            AST.TInt64;
            AST.TInt128;
            AST.TUInt8;
            AST.TUInt16;
            AST.TUInt32;
            AST.TUInt64;
            AST.TUInt128;
          ]
      in
      let valid, trait =
        let numeric = integer || typ = AST.TFloat64 in
        match operation with
        | AST.Add -> (numeric || typ = AST.TString, "Add")
        | AST.Sub -> (numeric, "Subtract")
        | AST.Mul -> (numeric, "Multiply")
        | AST.Div -> (numeric, "Divide")
        | AST.Mod -> (integer, "Modulo")
        | AST.Shl -> (integer, "ShiftLeft")
        | AST.Shr -> (integer, "ShiftRight")
        | AST.BitAnd -> (integer, "BitwiseAnd")
        | AST.BitOr -> (integer, "BitwiseOr")
        | AST.BitXor -> (integer, "BitwiseXor")
        | AST.Pow -> (numeric || typ = AST.TSum ("Float32", []), "Power")
        | _ -> (numeric, "Compare")
      in
      if valid then Ok ()
      else
        Error
          (CheckingDiagnostics.missingTraitMessage
             ("Darklang.Stdlib." ^ trait)
             [ typ ])

let requireOperator operation typ state =
  let typ = resolve state typ in
  Result.map
    (fun () ->
      match typ with
      | AST.TVar _ | AST.TInferenceVar _ ->
          { state with operators = (operation, typ) :: state.operators }
      | _ -> state)
    (validateOperator operation typ)

let requireSignedInteger typ state =
  { state with negations = typ :: state.negations }

let validateOperators state =
  let binary =
    List.fold_left
      (fun result (operation, typ) ->
        Result.bind result (fun () ->
            validateOperator operation (resolve state typ)))
      (Ok ()) state.operators
  in
  List.fold_left
    (fun result typ ->
      Result.bind result (fun () ->
          match resolve state typ with
          | AST.TVar _ | AST.TInferenceVar _ -> Ok ()
          | typ when WrittenIntegerLiteral.isSigned typ -> Ok ()
          | typ ->
              Error
                (CheckingDiagnostics.missingTraitMessage
                   "Darklang.Stdlib.Negate" [ typ ])))
    binary state.negations

let validateIntegerDomains state =
  List.fold_left
    (fun result (typ, value) ->
      Result.bind result (fun () ->
          match resolve state typ with
          | AST.TVar _ | AST.TInferenceVar _ -> Ok ()
          | typ when WrittenIntegerLiteral.isInteger typ -> Ok ()
          | typ -> WrittenIntegerLiteral.validate typ value))
    (Ok ()) state.integers

let constrain first second state =
  let first = resolve state first and second = resolve state second in
  match Unification.reconcileTypes None first second with
  | None ->
      Error
        ("Expected "
        ^ CheckingDiagnostics.diagnosticTypeText first
        ^ ", got "
        ^ CheckingDiagnostics.diagnosticTypeText second)
  | Some unified ->
      Result.bind (Unification.matchTypes first unified) (fun firstBindings ->
          Result.bind (Unification.matchTypes second unified)
            (fun secondBindings ->
              let bindings =
                List.filter
                  (fun (name, _) -> S.mem name state.flexible)
                  (firstBindings @ secondBindings)
              in
              if bindings = [] then Ok state
              else
                Result.bind
                  (Unification.consolidateBindings
                     (M.bindings state.substitution @ bindings))
                  (fun substitution ->
                    let state = { state with substitution } in
                    Result.map (fun () -> state)
                      (Result.bind (validateIntegerDomains state) (fun () ->
                           validateOperators state)))))

(* operands nothing pins down, like `fun(a, b) -> a - b` over empty lists, are
   Int64 like dark's unsuffixed literals, so the lambda still has a type *)
let defaultOperands state =
  List.fold_left
    (fun result (_, typ) ->
      Result.bind result (fun state ->
          match resolve state typ with
          | (AST.TVar name | AST.TInferenceVar (_, name)) as typ
            when Unification.isInferenceVar name ->
              constrain typ AST.TInt64
                { state with flexible = S.add name state.flexible }
          | _ -> Ok state))
    (Ok state) state.operators

let freshenType rigid typ state =
  let rec freshen mapping state typ =
    let many mapping state types =
      let reversed, mapping, state =
        List.fold_left
          (fun (reversed, mapping, state) typ ->
            let typ, mapping, state = freshen mapping state typ in
            (typ :: reversed, mapping, state))
          ([], mapping, state) types
      in
      (List.rev reversed, mapping, state)
    in
    match typ with
    | AST.TVar name when S.mem name rigid -> (typ, mapping, state)
    | (AST.TVar name | AST.TInferenceVar (_, name))
      when S.mem name state.flexible ->
        (typ, mapping, state)
    | AST.TVar name | AST.TInferenceVar (_, name) -> (
        match M.find_opt name mapping with
        | Some typ -> (typ, mapping, state)
        | None ->
            let fresh =
              state.variablePrefix ^ string_of_int state.nextVariable
            in
            let typ = AST.TInferenceVar (fresh, fresh) in
            ( typ,
              M.add name typ mapping,
              {
                state with
                nextVariable = state.nextVariable + 1;
                flexible = S.add fresh state.flexible;
              } ))
    | AST.TFunction (args, result) ->
        let args, mapping, state = many mapping state args in
        let result, mapping, state = freshen mapping state result in
        (AST.TFunction (args, result), mapping, state)
    | AST.TTuple args ->
        let args, mapping, state = many mapping state args in
        (AST.TTuple args, mapping, state)
    | AST.TRecord (name, args) | AST.TSum (name, args) ->
        let args, mapping, state = many mapping state args in
        let typ =
          match typ with
          | AST.TRecord _ -> AST.TRecord (name, args)
          | _ -> AST.TSum (name, args)
        in
        (typ, mapping, state)
    | AST.TList value | AST.TStream value ->
        let value, mapping, state = freshen mapping state value in
        let typ =
          match typ with
          | AST.TList _ -> AST.TList value
          | _ -> AST.TStream value
        in
        (typ, mapping, state)
    | AST.TDict (key, value) ->
        let key, mapping, state = freshen mapping state key in
        let value, mapping, state = freshen mapping state value in
        (AST.TDict (key, value), mapping, state)
    | _ -> (typ, mapping, state)
  in
  let typ, _, state = freshen M.empty state (resolve state typ) in
  (typ, state)

let checkInteger expected value state =
  let defer typ state =
    Ok (typ, { state with integers = (typ, value) :: state.integers })
  in
  match expected with
  | None ->
      let typ, state = freshenType S.empty (AST.TVar "integer") state in
      defer typ state
  | Some ((AST.TInferenceVar (_, name) | AST.TVar name) as typ)
    when S.mem name state.flexible ->
      defer typ state
  | _ ->
      Result.map
        (fun typ -> (typ, state))
        (WrittenIntegerLiteral.contextualType expected value)

let hasPendingInteger state typ =
  match resolve state typ with
  | (AST.TInferenceVar _ | AST.TVar _) as typ ->
      List.exists
        (fun (integerType, _) -> resolve state integerType = typ)
        state.integers
  | _ -> false

let hasPendingIntegerInType state typ =
  let names = Types.collectTypeVarsInType (resolve state typ) [] in
  names <> []
  && List.exists
       (fun (integerType, _) ->
         match resolve state integerType with
         | AST.TInferenceVar (_, name) | AST.TVar name -> List.mem name names
         | _ -> false)
       state.integers

let requireTrait available (name, args) state =
  let obligation = (name, List.map (resolve state) args) in
  if List.exists (hasPendingIntegerInType state) args then
    Ok { state with traits = (available, obligation) :: state.traits }
  else
    Result.map
      (fun () -> state)
      (TraitResolution.check
         (CheckedAST.traitCatalog state.symbols)
         available obligation)

let validateTraits state =
  List.fold_left
    (fun result (available, (name, args)) ->
      Result.bind result (fun () ->
          TraitResolution.check
            (CheckedAST.traitCatalog state.symbols)
            available
            (name, List.map (resolve state) args)))
    (Ok ()) state.traits
  |> Result.map (fun () -> state)

let defaultIntegerVariables select state =
  let substitution =
    List.fold_left
      (fun substitution (typ, _) ->
        match Types.applySubst substitution typ with
        | (AST.TInferenceVar (_, name) | AST.TVar name)
          when Unification.isInferenceVar name && select name ->
            M.add name AST.TInt64 substitution
        | _ -> substitution)
      state.substitution state.integers
  in
  { state with substitution }

let defaultRelatedIntegers types state =
  let names =
    List.fold_left
      (fun names typ -> Types.collectTypeVarsInType (resolve state typ) names)
      [] types
  in
  defaultIntegerVariables (fun name -> List.mem name names) state

let defaultIntegers state =
  let state = defaultIntegerVariables (fun _ -> true) state in
  Result.map
    (fun () -> state)
    (List.fold_left
       (fun result (typ, value) ->
         Result.bind result (fun () ->
             WrittenIntegerLiteral.validate (resolve state typ) value))
       (validateOperators state) state.integers)

let update operation state =
  let value, symbols = operation state.symbols in
  (value, { state with symbols })

let allocateBinding name = update (CheckedAST.allocateBinding name)
let internFunction name = update (CheckedAST.internFunction name)
let internType name = update (CheckedAST.internType name)

let internField owner name index =
  update (CheckedAST.internField owner name index)

let internConstructor owner name tag =
  update (CheckedAST.internConstructor owner name tag)

let nextBindingOrdinal state = CheckedAST.nextBindingOrdinal state.symbols
