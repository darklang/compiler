(* DeclarationSupport.mli - Typed function parameters. *)
val parseParam :
  ParserSupport.parserState -> int -> WrittenTypes.fnParam list * int

val parseParams :
  ParserSupport.parserState -> int -> WrittenTypes.fnParam list * int
