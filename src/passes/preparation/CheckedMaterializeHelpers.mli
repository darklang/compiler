(* Materialize comparison helpers after specialization entirely in checked syntax. *)
(* Names cover the rewritten inputs and previous rounds. Generated bodies
   are still pending and must participate in the next round. *)
type batch = private {
  symbols : CheckedAST.symbols;
  generated : CheckedAST.topLevel list;
  rewritten : CheckedAST.topLevel list;
  names : StringOrder.Set.t;
}

val materializeBatch :
  previous:StringOrder.Set.t ->
  isCompiled:(string -> bool) ->
  CheckedAST.symbols ->
  Types.aliasRegistry ->
  Types.indexedTypeRegistry ->
  Types.variantLookup ->
  Types.indexedSumTypeRegistry ->
  CheckedAST.topLevel list ->
  batch

val materializeEqHelpersInTopLevelsWithIndexedSums :
  ?isCompiled:(string -> bool) ->
  CheckedAST.symbols ->
  Types.aliasRegistry ->
  Types.indexedTypeRegistry ->
  Types.variantLookup ->
  Types.indexedSumTypeRegistry ->
  CheckedAST.topLevel list ->
  CheckedAST.symbols * CheckedAST.topLevel list

val materializeEqHelpersInTopLevels :
  CheckedAST.symbols ->
  Types.aliasRegistry ->
  Types.indexedTypeRegistry ->
  Types.variantLookup ->
  CheckedAST.topLevel list ->
  CheckedAST.symbols * CheckedAST.topLevel list
