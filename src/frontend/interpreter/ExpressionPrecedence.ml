(* ExpressionPrecedence.ml - Operator precedence, offside applications, and field postfixes. *)
[@@@warning "-4"]

open Tokenizer
open ParserSupport
module WT = WrittenTypes

type grammar = {
  parseExpr : parserState -> int -> WT.expr * int;
  parsePrimary : parserState -> int -> WT.expr * int;
}

(*
   left-assoc binary level
   --- infix expressions: one precedence-climbing loop ---
   Binding powers, loosest → tightest (higher binds tighter); a right-assoc
   op recurses at its own power so it nests to the right.
   1 `||`   2 `&&`   3 `== != < > <= >=`   4 `|`   5 `^`   6 `&`
   7 `<< >>`   8 `@` (right)   9 `+ -`   10 `* / %`   11 `**` (right)
   The bitwise levels follow Python's order rather than C's: they bind TIGHTER
   than the comparisons, so `a & b == c` is `(a & b) == c` and not C's
   `a & (b == c)`. Every pre-existing operator keeps its relative position.
   `@` desugars to `Stdlib.List.concat` (there is no WT infix for it); `**` is
   exponentiation and nests right: `2 ** 3 ** 2 = 2 ** (3 ** 2)`.
*)
let infixBindingPower = function
  | TOr -> Some (1, false)
  | TAnd -> Some (2, false)
  | TEqEq | TNeq | TLt | TGt | TLte | TGte -> Some (3, false)
  | TBar -> Some (4, false)
  | TBitXor -> Some (5, false)
  | TBitAnd -> Some (6, false)
  | TShl | TShr -> Some (7, false)
  | TAt -> Some (8, true)
  | TPlus | TMinus -> Some (9, false)
  | TStar | TSlash | TPercent -> Some (10, false)
  | TStarStar -> Some (11, true)
  | _ -> None

let rec parseInfix grammar state index =
  let left, next = parseApp grammar state index in
  parseInfixRhs grammar state 1 left next

(*
   The operator must belong to THIS statement: same row as the left
   operand's end, or inside parens, or an indented continuation. Otherwise
   a following statement that starts with a prefix operator (`1L\n-8L …`)
   would be wrongly glued on as `1L - 8L …`. On a new line, a pure infix
   operator at the statement column continues (`x\n* y` — `*` can't start
   a statement), but `-` there begins a new statement (a negative literal),
   so it must be indented PAST it. This rule is identical for every caller.
   A `|` belonging to an enclosing match is that match's arm separator, not
   bitwise-or; leave it for `parseMatch`.
   climb: the RHS folds in everything binding tighter (or equally
   tight, for a right-assoc op) before this level continues.
*)
and parseInfixRhs grammar state minimum first next =
  let left = ref first and stop = ref next and more = ref true in
  while !more do
    let scope = Stack.top state.scopes in
    let anchor = scope.stmtCol and column = (rng state !stop).start.column in
    let continues =
      (rng state !stop).start.row = (WT.exprRange !left).end_.row
      || anchor < 0
      ||
      if scope.stmtExact then tok state !stop <> TMinus || column <> anchor
      else if tok state !stop = TMinus then column > anchor
      else column >= anchor
    in
    match infixBindingPower (tok state !stop) with
    | Some _ when tok state !stop = TBar && barStartsArm state !stop ->
        more := false
    | Some (power, rightAssociative) when power >= minimum && continues ->
        let operator = tok state !stop and opRange = rng state !stop in
        let right, next = parseApp grammar state (!stop + 1) in
        let right, next =
          parseInfixRhs grammar state
            (if rightAssociative then power else power + 1)
            right next
        in
        let range = span (WT.exprRange !left) (WT.exprRange right) in
        (left :=
           match operator with
           | TAt ->
               let name =
                 {
                   WT.range = opRange;
                   modules =
                     [
                       ({ WT.range = opRange; name = "Stdlib" }, opRange);
                       ({ WT.range = opRange; name = "List" }, opRange);
                     ];
                   origin = WT.Generated;
                   fn = { WT.range = opRange; name = "concat" };
                 }
               in
               WT.EApply
                 (range, WT.EFnName (opRange, name), [], [ !left; right ])
           | _ ->
               WT.EInfix
                 ( range,
                   ( opRange,
                     match infixOf operator with
                     | Some infix -> infix
                     | None ->
                         Crash.crash
                           "Validated precedence operator has no infix \
                            operation" ),
                   !left,
                   right ));
        stop := next
    | _ -> more := false
  done;
  (!left, !stop)

and parseParenArguments grammar state index sink =
  let opening = rng state index in
  withStmtColExact state (rng state (index + 1)).start.column (fun () ->
      let stop = ref (index + 1) and more = ref true in
      while
        !more
        && tok state !stop <> TRParen
        && tok state !stop <> TEOF
        && not (declBarrier state !stop)
      do
        let value, after = grammar.parseExpr state !stop in
        RevBuffer.add sink value;
        if tok state after = TComma then stop := after + 1
        else if after > !stop then begin
          if tok state after <> TRParen then
            requireElementSeparator state (WT.exprRange value) after
              "a comma or newline between arguments";
          stop := after
        end
        else more := false
      done;
      let after =
        if tok state !stop = TRParen then !stop + 1
        else begin
          errUnclosed state !stop ")" "(" opening;
          !stop
        end
      in
      if RevBuffer.length sink = 0 then
        RevBuffer.add sink (WT.EUnit (span opening (rng state (after - 1))));
      after)

(* Prefix operators apply to the whole call, so `-f(x)` negates its result. *)
and parsePrefixBuiltin grammar state index builtinName =
  let operand, after = parseApp grammar state (index + 1) in
  let range = rng state index in
  let name =
    {
      WT.range;
      modules = [ ({ WT.range; name = "Builtin" }, range) ];
      origin = WT.Generated;
      fn = { WT.range; name = builtinName };
    }
  in
  ( WT.EApply
      ( span range (WT.exprRange operand),
        WT.EFnName (range, name),
        [],
        [ operand ] ),
    after )

and apply callee arguments ending =
  let range = span (WT.exprRange callee) ending in
  match callee with
  | WT.EApply (_, fn, typeArgs, []) -> WT.EApply (range, fn, typeArgs, arguments)
  | WT.EVariable (nameRange, name) ->
      let fn =
        WT.EFnName
          ( nameRange,
            {
              WT.range = nameRange;
              modules = [];
              origin = WT.Explicit;
              fn = { WT.range = nameRange; name };
            } )
      in
      WT.EApply (range, fn, [], arguments)
  | _ -> WT.EApply (range, callee, [], arguments)

and isCallable = function
  | WT.EVariable _ | WT.EFnName _ | WT.EApply _ | WT.EUnwrap _
  | WT.ERecordFieldAccess _ | WT.ELambda _ ->
      true
  | _ -> false

and parseApp grammar state index =
  let callee, next = parseAtom grammar state index in
  let constructor =
    match callee with WT.EEnum (_, _, _, [], _) -> true | _ -> false
  in
  let startsLegacyArgument at =
    (canStartAtom (tok state at) || isNegLitArg state at)
    && offsideContinues state index at
  in
  if (constructor || isCallable callee) && startsLegacyArgument next then begin
    let message =
      if constructor then
        "a constructor's fields go in parentheses, separated by commas"
      else "arguments go in parentheses, separated by commas"
    in
    err state DiagnosticCode.unexpected next message;
    (* Consume the obsolete arguments to resume at the next expression boundary. *)
    let arguments = RevBuffer.create ()
    and stop = ref next
    and progress = ref true in
    while !progress && startsLegacyArgument !stop do
      let value, after = parseAtom grammar state !stop in
      RevBuffer.add arguments value;
      progress := after > !stop;
      stop := after
    done;
    let ending = rng state (!stop - 1) in
    let arguments = RevBuffer.toList arguments in
    let recovered =
      match callee with
      | WT.EEnum (range, name, case, [], dot) ->
          WT.EEnum (span range ending, name, case, arguments, dot)
      | _ -> apply callee arguments ending
    in
    (recovered, !stop)
  end
  else (callee, next)

and parseAtom grammar state index =
  let value, next = grammar.parsePrimary state index in
  if tok state index = TFun then (value, next)
  else
    let value, next = parsePostfix state value next in
    parseCalls grammar state index value next

and parseCalls grammar state head callee index =
  if
    isCallable callee
    && tok state index = TLParen
    && ((rng state (index - 1)).end_ = (rng state index).start
       || offsideContinues state head index)
  then begin
    let args = RevBuffer.create () in
    let next = parseParenArguments grammar state index args in
    let called = apply callee (RevBuffer.toList args) (rng state (next - 1)) in
    let value, next = parsePostfix state called next in
    parseCalls grammar state head value next
  end
  else (callee, index)

(*
   postfix `.field` record access (left-assoc, chains)
*)
and parsePostfix state value index =
  let access dot field name =
    WT.ERecordFieldAccess
      (span (WT.exprRange value) field, value, (field, name), dot)
  in
  let digits text =
    text <> "" && String.for_all (fun c -> c >= '0' && c <= '9') text
  in
  match (tok state index, fieldTok state (index + 1)) with
  | TQuestion, _ ->
      let question = rng state index in
      if (rng state (index - 1)).end_ <> question.start then
        errFull state DiagnosticCode.unexpected index
          "'?' must come directly after its operand, with no space" []
          (Some "write `value?`, or `f(x)?` for a call");
      parsePostfix state
        (WT.EUnwrap (span (WT.exprRange value) question, value, question))
        (index + 1)
  | TDot, TIdent name ->
      let dot = rng state index and field = rng state (index + 1) in
      parsePostfix state
        (WT.ERecordFieldAccess
           (span (WT.exprRange value) field, value, (field, name), dot))
        (index + 2)
  | TDot, (TInt _ | TInt64 _) when digits (txt state (index + 1)) ->
      parsePostfix state
        (access (rng state index)
           (rng state (index + 1))
           (txt state (index + 1)))
        (index + 2)
  | TDot, TFloat _
    when match String.split_on_char '.' (txt state (index + 1)) with
         | [ a; b ] -> digits a && digits b
         | _ -> false ->
      let text = txt state (index + 1) in
      let first = String.index text '.' in
      let a = String.sub text 0 first
      and b = String.sub text (first + 1) (String.length text - first - 1) in
      let range = rng state (index + 1) in
      let at col = { range.start with column = range.start.column + col } in
      let aRange = { start = range.start; end_ = at first } in
      let dot = { start = at first; end_ = at (first + 1) } in
      let bRange = { start = at (first + 1); end_ = range.end_ } in
      let inner = access (rng state index) aRange a in
      parsePostfix state
        (WT.ERecordFieldAccess
           (span (WT.exprRange inner) bRange, inner, (bRange, b), dot))
        (index + 2)
  | ( TDot,
      ( TInt _ | TInt64 _ | TInt128 _ | TInt8 _ | TInt16 _ | TInt32 _ | TUInt8 _
      | TUInt16 _ | TUInt32 _ | TUInt64 _ | TUInt128 _ | TFloat _ ) ) ->
      let text = txt state (index + 1) in
      if not state.toks.(index + 1).Lexer.lexError then
        errFull state DiagnosticCode.expected (index + 1)
          ("expected a tuple element number after '.', found '" ^ text ^ "'")
          [] (Some "tuple elements are plain numbers counting from 1: t.1, t.2");
      let stop = ref 0 in
      while
        !stop < String.length text && text.[!stop] >= '0' && text.[!stop] <= '9'
      do
        incr stop
      done;
      parsePostfix state
        (access (rng state index)
           (rng state (index + 1))
           (String.sub text 0 !stop))
        (index + 2)
  | _ -> (value, index)
