(* Parser.mli - Recoverable syntax, validated execution input, and diagnostic rendering. *)
val parseExpr : ParserSupport.parserState -> int -> WrittenTypes.expr * int

val parseTokensAt :
  ?origin:WrittenTypes.fnOrigin ->
  int ->
  ParserSupport.ItemScope.t ->
  Lexer.spannedToken array ->
  ParserSupport.parseResult

val parseTokens : Lexer.spannedToken array -> ParserSupport.parseResult
val parse : string -> ParserSupport.parseResult

val parseLexed :
  Lexer.spannedToken list * (Tokenizer.tokenRange * string) list ->
  ParserSupport.parseResult

val parseFor :
  ?origin:WrittenTypes.fnOrigin ->
  Validation.mode ->
  string ->
  (Validation.validatedSourceFile, ParserSupport.diagnostic list) result

val renderDiagnostic : string -> ParserSupport.diagnostic -> string
