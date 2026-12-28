(*
   The hand-written parser: source → range-complete `WrittenTypes` tree, capturing
   fine-grained keyword/symbol/operator ranges (not just node spans) for the highlighter /
   LSP. Recovers from errors, returning diagnostics alongside a best-effort tree.
   Pos, TokenRange, Token
   SpannedToken, tokenize
*)
(* Parser.ml - Assemble the pinned interpreter grammar and enforce post-syntax validation. *)
[@@@warning "-4"]

open Tokenizer
open ParserSupport
module WT = WrittenTypes

(*
   anchor arg-offside at this construct's column so a let value / if cond /
   match expr doesn't grab the following body (`let x = v\n body`)
*)
let stackExhaustionDiagnostic () =
  {
    code = DiagnosticCode.tooDeep;
    severity = DiagError;
    range = { start = { row = 0; column = 0 }; end_ = { row = 0; column = 0 } };
    message = "nesting too deep for the available stack; parsing abandoned";
    related = [];
    hint = Some "Split the expression into intermediate bindings.";
  }

let rec parseExpr state index =
  ExpressionControl.parseExpr
    { ExpressionControl.parseExpr; parseInfix }
    state index

and parseInfix state index =
  ExpressionPrecedence.parseInfix
    { ExpressionPrecedence.parseExpr; parsePrimary }
    state index

and parseApp state index =
  ExpressionPrecedence.parseApp
    { ExpressionPrecedence.parseExpr; parsePrimary }
    state index

(*
   an indentation-delimited sequence of statements (function / if-branch / match
   arm / lambda body): same-column statements on new lines fold into nested
   EStatement. Fresh scope so statements separate by column.
*)
and parseBlock state index =
  ExpressionControl.parseBlock
    { ExpressionControl.parseExpr; parseInfix }
    state index

(*
   `128y` etc. — only valid negated
   unary minus on a numeric literal: `-5L`, `-2.0` (infix `a - b` is handled in
   parseInfixRhs, so a `-` reaching here always prefixes a literal)
   unary minus on a non-literal (`-x`, `-(expr)`, `-f(x)`) → `Builtin.negate`
   applied to the whole application, so `-f(x)` groups as `-(f(x))`, not `(-f)(x)`
   (minus binds looser than application). Infix ops still bind looser than the
   minus: `-a + b` is `(-a) + b`, since `+` can't start an application arg.
   Adjacent type arguments apply to a function, enum constructor, or record
   type. A spaced `<` starts a comparison. Constructor fields use a
   parenthesized argument list, with an extra pair of parentheses around a
   tuple field. Prefix operators consume the application to their right.
   recovery: an explicit error-hole node; leave closing/separating/decl-start
   tokens for the enclosing construct (so a group/list still closes and
   the next declaration survives); skip one token otherwise
*)
and parsePrimary state index =
  ExpressionPrimary.parsePrimary
    {
      ExpressionPrimary.parseExpr;
      parseBlock;
      parseApp;
      parseParenArguments;
      parseInterpString;
    }
    state index

(* Calls and constructors share a parenthesized argument list.
   A tuple argument needs its own parentheses. An empty list passes unit. *)
and parseParenArguments state index sink =
  ExpressionPrecedence.parseParenArguments
    { ExpressionPrecedence.parseExpr; parsePrimary }
    state index sink

(*
   `$"text {expr} text"` — re-scan the token's source text, deriving exact ranges
   for the literal segments and each `{expr}`; the embedded expression is parsed by
   re-tokenizing its slice and offsetting the sub-token ranges to real positions.
   includes `$"` … `"`
   position of `$`
   offsets of each line start within fullText, computed once — posAt is then
   a binary search instead of a from-zero rescan (which was O(len²) across a
   long interpolated string's many segment boundaries)
   last line start <= off
   `{{`/`}}` are the source-level doubling escape for literal braces; resolve
   them on the RAW text FIRST so braces produced by `\{`/`\}` unescaping
   below aren't then collapsed (`\{\{` must yield `{{`, not `{`).
   regular `$'…'` literal parts get escapes processed (`\'`, `\n`, `\{`, …);
   triple-quoted `$"""…"""` stays raw but is NFC-normalized (like `unescape`)
   so both lowerings see canonical bytes.
   Skip complete escapes before looking for quotes or braces (regular only).
   Each `{expr}` body parses via a recursive parseTokensAt with fresh
   state, so interpolation nesting = recursion depth REGARDLESS of the
   expression depth guard. Uncapped, a `$"{$"{…}"}"` bomb is an
   uncatchable StackOverflow that kills the process.
   sub-token/diagnostic positions are relative to exprText; offset
   them to real source positions
   lexical-recovery diagnostics from inside `{…}` (unterminated
   literals etc.) surface like any other — previously dropped
   Parse `{...}` as an expression. Package declaration scope applies
   only to the outer file, not to interpolation contents.
   surface parse errors from inside the interpolation `{…}` (their
   ranges are already offset to the outer source) rather than dropping them
   a hard tokenize failure inside `{…}` (e.g. nesting cap) was
   previously swallowed as a silent unit
*)
and parseInterpString state index =
  ExpressionInterpolation.parseInterpString
    (parseTokensAt ~origin:state.origin)
    state index

(*
   Parse a pre-tokenized stream. Part of the rec chain so string interpolation
   can recursively parse the (range-offset) sub-tokens of each `{expr}`.
*)
and parseTokensAt ?(origin = WT.Explicit) depth scope tokens =
  let state = makeState ~origin depth tokens in
  try FileParser.parseFile { FileParser.parseExpr; parseBlock } scope state
  with Stack_overflow when depth = 0 ->
    { parsed = None; diagnostics = [ stackExhaustionDiagnostic () ] }

let parseTokens tokens = parseTokensAt 0 ItemScope.Script tokens

let lexical range message =
  {
    code = DiagnosticCode.lex;
    severity = DiagError;
    range;
    message;
    related = [];
    hint = None;
  }

let zero = { start = { row = 0; column = 0 }; end_ = { row = 0; column = 0 } }

(*
   lexical-recovery diagnostics (malformed lexemes the tokenizer recovered from)
   are surfaced alongside the parser's own diagnostics.
*)
let parseLexedWithRootScope ?origin rootScope (tokens, lexDiagnostics) =
  let result = parseTokensAt ?origin 0 rootScope (Array.of_list tokens) in
  {
    result with
    diagnostics =
      List.map (fun (range, message) -> lexical range message) lexDiagnostics
      @ result.diagnostics;
  }

let parseSyntaxWithRootScope ?origin rootScope source =
  match Lexer.tokenize source with
  | Error message -> { parsed = None; diagnostics = [ lexical zero message ] }
  | Ok lexed -> parseLexedWithRootScope ?origin rootScope lexed

(*
   Parse for tooling: return a recoverable tree and include mode-independent
   structural diagnostics after a clean syntax pass.
   Tree-wide rules have one implementation in Validation. Run them only
   after a clean syntax pass so recovery holes do not create cascaded errors.
*)
let withStructure (result : parseResult) =
  let structural =
    match (result.diagnostics, result.parsed) with
    | [], Some (WT.SourceFile file) ->
        List.map diagnosticOfValidationIssue (Validation.validateStructure file)
    | _ -> []
  in
  { result with diagnostics = result.diagnostics @ structural }

(*
   Parse for execution: syntax, structural, and file-purpose validation run
   once, and only a validated source file can be returned on success.
*)
let parseForUnchecked ?origin mode source =
  let scope =
    match mode with
    | Validation.Package -> ItemScope.Module
    | Validation.Script | Validation.Test -> ItemScope.Script
  in
  let result = parseSyntaxWithRootScope ?origin scope source in
  match (result.diagnostics, result.parsed) with
  | [], Some (WT.SourceFile file) -> (
      match Validation.validate mode file with
      | Ok value -> Ok value
      | Error issues ->
          Error
            (List.map diagnosticOfValidationIssue
               (ParserDependencies.toList issues)))
  | (_ :: _ as diagnostics), _ -> Error diagnostics
  | [], None ->
      Error
        [
          {
            code = DiagnosticCode.unexpected;
            severity = DiagError;
            range = zero;
            message = "Parser did not produce a source tree";
            related = [];
            hint = None;
          };
        ]

let parse source =
  try withStructure (parseSyntaxWithRootScope ItemScope.Script source)
  with Stack_overflow ->
    { parsed = None; diagnostics = [ stackExhaustionDiagnostic () ] }

(* [parse] for source already tokenized with [Lexer.tokenize]. *)
let parseLexed lexed =
  try withStructure (parseLexedWithRootScope ItemScope.Script lexed)
  with Stack_overflow ->
    { parsed = None; diagnostics = [ stackExhaustionDiagnostic () ] }

let parseFor ?origin mode source =
  try parseForUnchecked ?origin mode source
  with Stack_overflow -> Error [ stackExhaustionDiagnostic () ]

(*
   Render a diagnostic for humans: code, position, message, a source snippet
   with caret markers, related locations, and the hint if any. E.g.
   error[PARSE-UNCLOSED] at 1:9: expected ']' to close the '[' at line 1:9, found end of file
   1 | let x = [1L; 2L
   |         ^
   note: the '[' opened here (1:9)
*)
let renderDiagnostic source (diagnostic : diagnostic) =
  let lines = Array.of_list (String.split_on_char '\n' source) in
  let snippet range =
    if range.start.row < 0 || range.start.row >= Array.length lines then []
    else
      let original = Text.scalars lines.(range.start.row) in
      let length = ref (Array.length original) in
      while !length > 0 && original.(!length - 1) = 13 do
        decr length
      done;
      let line = Text.ofScalars (Array.sub original 0 !length) in
      let number = string_of_int (range.start.row + 1) in
      let column = max 0 (min range.start.column !length) in
      let width =
        if range.start.row = range.end_.row then
          max 1
            (min
               (range.end_.column - range.start.column)
               (max 1 (!length - column)))
        else 1
      in
      [
        "  " ^ number ^ " | " ^ line;
        "  "
        ^ String.make (String.length number) ' '
        ^ " | " ^ String.make column ' ' ^ String.make width '^';
      ]
  in
  let first =
    Printf.sprintf "error[%s] at %d:%d: %s" diagnostic.code
      (diagnostic.range.start.row + 1)
      (diagnostic.range.start.column + 1)
      diagnostic.message
  in
  let related =
    List.concat_map
      (fun (range, note) ->
        Printf.sprintf "  note: %s (%d:%d)" note (range.start.row + 1)
          (range.start.column + 1)
        :: snippet range)
      diagnostic.related
  in
  let hint =
    match diagnostic.hint with None -> [] | Some text -> [ "  hint: " ^ text ]
  in
  String.concat "\n" ((first :: snippet diagnostic.range) @ related @ hint)
