(* Source operator checking from WrittenOperatorSupport.ml, including structural equality. *)
module WT = WrittenTypes
module C = CheckedAST
open WrittenTypeSupport

let bind = Result.bind

(* Canonical mappings from the pinned interpreter's NumericTraits.ofInfix. *)
let traitMethod = function
  | WT.BinOp _ -> None
  | WT.InfixFnCall op ->
      let method_ =
        match op with
        | WT.ArithmeticPlus -> Some ("Add", "add")
        | WT.ArithmeticMinus -> Some ("Subtract", "subtract")
        | WT.ArithmeticMultiply -> Some ("Multiply", "multiply")
        | WT.ArithmeticDivide -> Some ("Divide", "divide")
        | WT.ArithmeticModulo -> Some ("Modulo", "modulo")
        | WT.ArithmeticPower -> Some ("Power", "power")
        | WT.ComparisonLessThan -> Some ("Compare", "lessThan")
        | WT.ComparisonLessThanOrEqual -> Some ("Compare", "lessThanOrEqualTo")
        | WT.ComparisonGreaterThan -> Some ("Compare", "greaterThan")
        | WT.ComparisonGreaterThanOrEqual ->
            Some ("Compare", "greaterThanOrEqualTo")
        | WT.BitwiseAnd -> Some ("BitwiseAnd", "bitwiseAnd")
        | WT.BitwiseOr -> Some ("BitwiseOr", "bitwiseOr")
        | WT.BitwiseXor -> Some ("BitwiseXor", "bitwiseXor")
        | WT.ShiftLeft -> Some ("ShiftLeft", "shiftLeft")
        | WT.ShiftRight -> Some ("ShiftRight", "shiftRight")
        | WT.ComparisonEquals | WT.ComparisonNotEquals -> None
      in
      Option.map
        (fun (traitName, methodName) ->
          ("Darklang.Stdlib." ^ traitName, methodName))
        method_

(* Explicit builtin calls use the same operand rules as infix syntax. *)
let builtinOperators =
  [
    ("add", WT.ArithmeticPlus);
    ("subtract", WT.ArithmeticMinus);
    ("multiply", WT.ArithmeticMultiply);
    ("divide", WT.ArithmeticDivide);
    ("modulo", WT.ArithmeticModulo);
    ("power", WT.ArithmeticPower);
    ("equals", WT.ComparisonEquals);
    ("notEquals", WT.ComparisonNotEquals);
    ("lessThan", WT.ComparisonLessThan);
    ("lessThanOrEqualTo", WT.ComparisonLessThanOrEqual);
    ("greaterThan", WT.ComparisonGreaterThan);
    ("greaterThanOrEqualTo", WT.ComparisonGreaterThanOrEqual);
    ("bitwiseAnd", WT.BitwiseAnd);
    ("bitwiseOr", WT.BitwiseOr);
    ("bitwiseXor", WT.BitwiseXor);
    ("shiftLeft", WT.ShiftLeft);
    ("shiftRight", WT.ShiftRight);
  ]

let builtinNames = List.map fst builtinOperators

let builtinInfix name =
  let name = if name = "__numericPower" then "power" else name in
  List.assoc_opt name builtinOperators
  |> Option.map (fun op -> WT.InfixFnCall op)

(* Decimal and Float32 are sums in the compiler. Their numeric builtins call
   the concrete operations on those representations. *)
let[@warning "-4"] numericBuiltinModule op typ =
  match (op, typ) with
  | AST.Mod, AST.TSum ("Decimal", []) -> Some "Decimal"
  | ( ( AST.Add | AST.Sub | AST.Mul | AST.Div | AST.Lt | AST.Lte | AST.Gt
      | AST.Gte ),
      AST.TSum ((("Decimal" | "Float32") as name), []) ) ->
      Some name
  | _ -> None

let[@warning "-4"] checkOperator ~builtin checkExpression checkedLiteral globals
    locals symbols expected infix left right =
  let check = checkExpression globals locals in
  let bare = function
    | WT.EInt64 (_, _, suffix) -> isBare suffix
    | _ -> false
  in
  (* a fraction takes a Float32 side's type; any other mismatch stays an error *)
  let fraction = function WT.EFloat _ -> true | _ -> false in
  let arithmetic =
    match infix with
    | WT.InfixFnCall
        ( WT.ArithmeticPlus | WT.ArithmeticMinus | WT.ArithmeticMultiply
        | WT.ArithmeticDivide | WT.ArithmeticModulo | WT.ArithmeticPower
        | WT.BitwiseAnd | WT.BitwiseOr | WT.BitwiseXor | WT.ShiftLeft
        | WT.ShiftRight ) ->
        true
    | _ -> false
  in
  (* the left side of an arithmetic operator has the result's type, so a bare number
     there takes the right side's type or the result's *)
  let leftExpected =
    if (not (bare left)) || bare right then
      if arithmetic then expected else None
    else
      match check symbols None right with
      | Ok
          ( (( AST.TInt8 | AST.TUInt8 | AST.TInt16 | AST.TUInt16 | AST.TInt32
             | AST.TUInt32 | AST.TUInt64 | AST.TInt128 | AST.TUInt128 | AST.TInt
               ) as typ),
            _,
            _ ) ->
          Some typ
      | _ -> None
  in
  let float32 = AST.TSum ("Float32", []) in
  let leftExpected =
    if not (fraction left) then leftExpected
    else if fraction right then
      if
        arithmetic
        && Option.map (WrittenCheckingState.resolve symbols) expected
           = Some float32
      then Some float32
      else leftExpected
    else
      match check symbols None right with
      | Ok (typ, _, _) when typ = float32 -> Some float32
      | _ -> leftExpected
  in
  bind (check symbols leftExpected left)
    (fun (leftType, checkedLeft, afterLeft) ->
      let rec needsEnumContext = function
        | WT.EEnum _ -> true
        | WT.ETuple (_, first, _, second, rest, _, _) ->
            List.exists needsEnumContext (first :: second :: List.map snd rest)
        | WT.EList (_, contents, _, _) ->
            List.exists (fun (item, _) -> needsEnumContext item) contents
        | _ -> false
      in
      let rightExpected =
        match infix with
        | WT.InfixFnCall (WT.ComparisonEquals | WT.ComparisonNotEquals) ->
            if
              needsEnumContext right || bare right
              || (fraction right && leftType = float32)
            then Some leftType
            else None
        | _ -> Some leftType
      in
      let operands =
        let mismatch wanted actual _ =
          let hint =
            match (wanted, actual) with
            | AST.TString, _ when infix = WT.InfixFnCall WT.ArithmeticPlus ->
                ". To join them, make the " ^ typeText actual
                ^ {| a String with `Stdlib.display`, or interpolate it: `$"total: {n}"`.|}
            | AST.TInt64, AST.TFloat64 | AST.TFloat64, AST.TInt64 ->
                ". Both sides must be the same type. Write the number with a \
                 decimal point, as `5.0`, or convert with \
                 `Stdlib.Int64.toFloat64(n)`."
            | _ -> ""
          in
          let operation =
            match infix with
            | WT.InfixFnCall (WT.ComparisonEquals | WT.ComparisonNotEquals) ->
                "equality check"
            | _ -> "numeric operation"
          in
          "Cannot perform " ^ operation ^ " on " ^ typeText wanted
          ^ " and " ^ typeText actual ^ hint
        in
        bind
          (explainMismatch check afterLeft rightExpected right
             (check afterLeft rightExpected right)
             mismatch)
          (fun (rightType, checkedRight, finalSymbols) ->
            let constrained =
              match infix with
              | WT.InfixFnCall (WT.ComparisonEquals | WT.ComparisonNotEquals)
                when WrittenCheckingState.hasPendingInteger finalSymbols
                       leftType
                     || WrittenCheckingState.hasPendingInteger finalSymbols
                          rightType ->
                  WrittenCheckingState.constrain leftType rightType finalSymbols
              | _ -> Ok finalSymbols
            in
            Result.map
              (fun symbols -> (rightType, checkedRight, symbols))
              constrained)
      in
      bind operands (fun (rightType, checkedRight, finalSymbols) ->
          let leftType = WrittenCheckingState.resolve finalSymbols leftType in
          let rightType = WrittenCheckingState.resolve finalSymbols rightType in
          let integer =
            List.mem leftType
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
          let unresolved =
            match leftType with
            | AST.TVar _ | AST.TInferenceVar _ -> true
            | _ -> false
          in
          let numeric = integer || leftType = AST.TFloat64 || unresolved in
          let mixed =
            (leftType = AST.TChar && rightType = AST.TString)
            || (leftType = AST.TString && rightType = AST.TChar)
          in
          let selection =
            match infix with
            | WT.BinOp WT.BinOpAnd -> (AST.And, leftType = AST.TBool, AST.TBool)
            | WT.BinOp WT.BinOpOr -> (AST.Or, leftType = AST.TBool, AST.TBool)
            | WT.InfixFnCall op -> (
                match op with
                | WT.ArithmeticPlus when leftType = AST.TString ->
                    (AST.StringConcat, rightType = AST.TString, AST.TString)
                | WT.ArithmeticPlus -> (AST.Add, numeric, leftType)
                | WT.ArithmeticMinus -> (AST.Sub, numeric, leftType)
                | WT.ArithmeticMultiply -> (AST.Mul, numeric, leftType)
                | WT.ArithmeticDivide -> (AST.Div, numeric, leftType)
                | WT.ArithmeticModulo -> (AST.Mod, numeric, leftType)
                | WT.ArithmeticPower ->
                    ( AST.Pow,
                      numeric || (builtin && leftType = float32),
                      leftType )
                | WT.BitwiseAnd -> (AST.BitAnd, integer || unresolved, leftType)
                | WT.BitwiseOr -> (AST.BitOr, integer || unresolved, leftType)
                | WT.BitwiseXor -> (AST.BitXor, integer || unresolved, leftType)
                | WT.ShiftLeft -> (AST.Shl, integer || unresolved, leftType)
                | WT.ShiftRight -> (AST.Shr, integer || unresolved, leftType)
                | WT.ComparisonEquals ->
                    ( AST.Eq,
                      structuralEqualityCompatible globals leftType rightType
                      && not mixed,
                      AST.TBool )
                | WT.ComparisonNotEquals ->
                    ( AST.Neq,
                      structuralEqualityCompatible globals leftType rightType
                      && not mixed,
                      AST.TBool )
                | WT.ComparisonLessThan -> (AST.Lt, numeric, AST.TBool)
                | WT.ComparisonLessThanOrEqual -> (AST.Lte, numeric, AST.TBool)
                | WT.ComparisonGreaterThan -> (AST.Gt, numeric, AST.TBool)
                | WT.ComparisonGreaterThanOrEqual ->
                    (AST.Gte, numeric, AST.TBool))
          in
          let implementation =
            let op, _, _ = selection in
            Option.bind (numericBuiltinModule op leftType) (fun modul ->
                Option.map
                  (fun (_, methodName) ->
                    let name = "__" ^ methodName in
                    let name =
                      match (modul, op) with
                      | "Decimal", (AST.Add | AST.Sub | AST.Mul | AST.Div) ->
                          name ^ "OrRaise"
                      | _ -> name
                    in
                    [ "Darklang"; "Stdlib"; modul; name ])
                  (traitMethod infix))
          in
          (* Like the interpreter's numeric fast path, infix operations on
             these primitive types use the same concrete functions. *)
          let dispatch =
            match
              (builtin || Option.is_some implementation, traitMethod infix)
            with
            | true, _ | _, None -> None
            | false, Some (traitName, methodName) ->
                let fast =
                  integer
                  || leftType = AST.TFloat64
                     && infix <> WT.InfixFnCall WT.ArithmeticModulo
                  || leftType = AST.TString
                     && infix = WT.InfixFnCall WT.ArithmeticPlus
                in
                let custom =
                  match leftType with
                  | AST.TRecord _ | AST.TSum _ | AST.TList _ | AST.TDict _
                  | AST.TTuple _ | AST.TFunction _ ->
                      true
                  | _ -> false
                in
                let use =
                  (not fast)
                  && (custom
                     || WrittenTraitSupport.proofAvailable globals
                          (WrittenCheckingState.symbols finalSymbols)
                          traitName leftType)
                in
                if
                  use && leftType <> AST.TNever && rightType <> AST.TNever
                  && Option.is_some
                       (resolveFunction globals
                          (String.split_on_char '.'
                             (traitName ^ "." ^ methodName)))
                then Some (traitName, methodName)
                else None
          in
          (* Main's `**` on Int128 and UInt128 is their Power implementation. *)
          let dispatch =
            match (dispatch, selection) with
            | None, (AST.Pow, _, _)
              when (not builtin)
                   && (leftType = AST.TInt128 || leftType = AST.TUInt128) ->
                Some ("Darklang.Stdlib.Power", "power")
            | _ -> dispatch
          in
          match dispatch with
          | Some (traitName, methodName) ->
              let range =
                {
                  Tokenizer.start = (WT.exprRange left).Tokenizer.start;
                  end_ = (WT.exprRange right).Tokenizer.end_;
                }
              in
              WrittenCallSupport.checkNamed checkExpression checkedLiteral
                globals locals symbols expected range
                (WrittenTraitSupport.namedMethod range traitName methodName)
                [] [ left; right ]
          | None -> (
              match (selection, implementation) with
              | _ when leftType = AST.TNever ->
                  checkedLiteral expected finalSymbols AST.TNever checkedLeft
              | _ when rightType = AST.TNever ->
                  checkedLiteral expected finalSymbols AST.TNever
                    (C.Sequence (checkedLeft, checkedRight))
              | _, Some name -> (
                  match resolveFunction globals name with
                  | Some signature ->
                      checkedLiteral expected finalSymbols signature.return
                        (C.Call
                           ( signature.id,
                             NonEmptyList.fromList [ checkedLeft; checkedRight ]
                           ))
                  | None ->
                      Error ("Unknown function '" ^ String.concat "." name ^ "'")
                  )
              | (AST.Pow, _, _), None
                when (not builtin) && leftType = AST.TInt128 ->
                  Error "Cannot perform numeric operation on Int128 and Int128"
              | (AST.Pow, _, _), None
                when (not builtin) && leftType = AST.TUInt128 ->
                  Error
                    "Cannot perform numeric operation on UInt128 and UInt128"
              | (((AST.Eq | AST.Neq) as op), true, resultType), None
                when match leftType with
                     | AST.TList _ | AST.TTuple _ | AST.TRecord _ | AST.TSum _
                     | AST.TDict _ | AST.TVar _ | AST.TInferenceVar _
                     | AST.TFunction _ ->
                         true
                     | _ -> false ->
                  let normalized =
                    if
                      Option.is_none
                        (Unification.reconcileTypes None leftType rightType)
                      && structuralEqualityCompatible globals leftType rightType
                    then
                      convertStructuralRecord globals leftType rightType
                        checkedRight finalSymbols
                    else Ok (checkedRight, finalSymbols)
                  in
                  bind normalized (fun (rightValue, symbols) ->
                      let marker =
                        ComparisonPlanning.internalTypeAppMarkerName
                          ComparisonPlanning.EqHelperDispatch
                      in
                      let id, symbols =
                        WrittenCheckingState.internFunction marker symbols
                      in
                      let equality =
                        C.TypeApp
                          ( id,
                            [ C.checkedType leftType ],
                            NonEmptyList.fromList [ checkedLeft; rightValue ] )
                      in
                      checkedLiteral expected symbols resultType
                        (if op = AST.Neq then C.UnaryOp (AST.Not, equality)
                         else equality))
              | (op, true, resultType), None ->
                  let required =
                    match op with
                    | AST.Add | AST.Sub | AST.Mul | AST.Div | AST.Mod | AST.Pow
                    | AST.Shl | AST.Shr | AST.BitAnd | AST.BitOr | AST.BitXor
                    | AST.Lt | AST.Gt | AST.Lte | AST.Gte ->
                        WrittenCheckingState.requireOperator op leftType
                          finalSymbols
                    | _ -> Ok finalSymbols
                  in
                  bind required (fun symbols ->
                      checkedLiteral expected symbols resultType
                        (C.BinOp (op, checkedLeft, checkedRight)))
              | ((AST.Eq | AST.Neq), false, _), None when mixed ->
                  Error "Cannot compare Char and String"
              | ((AST.Eq | AST.Neq), false, _), None ->
                  Error
                    ("Cannot perform equality check on " ^ typeText leftType
                   ^ " and " ^ typeText rightType)
              | _ when builtin ->
                  let name =
                    match List.find_opt (fun (_, op) -> infix = WT.InfixFnCall op) builtinOperators with
                    | Some (name, _) -> name
                    | None -> Crash.crash "A numeric builtin has no registered source name"
                  in
                  Error ("Builtin." ^ name ^ " does not support operands of type " ^ typeText leftType)
              | _ -> (
                  match traitMethod infix with
                  | Some (trait, _) ->
                      Error
                        (CheckingDiagnostics.missingTraitMessage trait
                           [ leftType ])
                  | None ->
                      Error ("Operator is unavailable for " ^ typeText leftType)
                  ))))

(* `&&` and `||` evaluate their right side only when it decides the result, so
   a non-Bool side raises the interpreter's error only once it runs. *)
let[@warning "-4"] check checkExpression checkedLiteral globals locals symbols
    expected infix left right =
  match infix with
  | WT.BinOp ((WT.BinOpAnd | WT.BinOpOr) as op) ->
      let check = checkExpression globals locals in
      let spelling, operator =
        if op = WT.BinOpAnd then ("&&", AST.And) else ("||", AST.Or)
      in
      let operand symbols side expr =
        defer check symbols AST.TBool expr (check symbols (Some AST.TBool) expr)
          (fun actual ->
            raising
              ("`" ^ spelling ^ "` only works on Bools, but its " ^ side
             ^ " side is " ^ withArticle actual)
              actual)
      in
      bind (operand symbols "left" left) (fun (leftType, left, symbols) ->
          if WrittenCheckingState.resolve symbols leftType = AST.TNever then
            checkedLiteral expected symbols AST.TNever left
          else
            bind (operand symbols "right" right) (fun (_, right, symbols) ->
                checkedLiteral expected symbols AST.TBool
                  (C.BinOp (operator, left, right))))
  | _ ->
      checkOperator ~builtin:false checkExpression checkedLiteral globals locals
        symbols expected infix left right

let checkBuiltin checkExpression checkedLiteral globals locals symbols expected
    infix left right =
  checkOperator ~builtin:true checkExpression checkedLiteral globals locals
    symbols expected infix left right
