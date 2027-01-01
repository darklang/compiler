(* SSAANF.mli - Typed control-flow form for optimized ANF operations. *)
type label = Label of int

module LabelMap : Map.S with type key = label

type terminator =
  | Return of ANF.atom
  | Jump of label * ANF.atom list
  | Branch of ANF.atom * label * label

type block = {
  label : label;
  parameters : ANF.typedParam list;
  operations : (ANF.tempId * ANF.cExpr) list;
  terminator : terminator;
}

type functionDef = {
  id : AST.functionId;
  name : string;
  typedParams : ANF.typedParam list;
  returnType : AST.semanticType;
  returnOwnership : ANF.returnOwnership;
  entry : label;
  blocks : block LabelMap.t;
  freshValueTypes : AST.semanticType RcTypeFacts.TempMap.t;
  entryRetained : ANF.tempId list;
      (** Parameters retained once before a self-tail loop: its owned loop
          state. Other entry retains belong to each iteration. *)
}

val returnsValue : block LabelMap.t -> block -> ANF.tempId -> bool
(** Whether the operations after the given definition only forward that value
    through pure aliases and unconditional joins to a return. *)

val freshValueGenerator : functionDef -> ANF.varGen

val extendRegistry :
  functionDef list ->
  TypeRegistries.functionRegistry ->
  TypeRegistries.functionRegistry

val constructFunction :
  ANF.varGen ->
  RcTypeFacts.typeContext ->
  LoweringCode.definition ->
  (functionDef, string) result
