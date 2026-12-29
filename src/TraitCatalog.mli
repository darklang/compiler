(* TraitCatalog.mli - Canonical, immutable trait metadata for static specialization. *)
type obligation = string * AST.semanticType list

type methodTarget = {
  name : string;
  typeArgs : AST.semanticType list;
  methodParams : string list;
}

type methodSignature = {
  typeParams : string list;
  parameters : AST.semanticType list;
  return : AST.semanticType;
}

type savedMethod = {
  call : HostedTraitCalls.methodCall;
  expected : methodSignature;
  target : methodSignature;
}

type savedBound = {
  obligation : obligation;
  methods : savedMethod list;
  complete : bool;
}

type dispatch = {
  traitName : string;
  methodName : string;
  arity : int;
  saved : savedMethod option;
}

type implementation = {
  identity : string;
  traitName : string;
  typeParams : string list;
  typeArgs : AST.semanticType list;
  bounds : obligation list;
  methods : methodTarget StringOrder.Map.t;
}

type t = {
  dispatches : dispatch StringOrder.Map.t;
  implementations : implementation StringOrder.Map.t;
  functionBounds : (string list * obligation list) StringOrder.Map.t;
  savedBounds : savedBound list StringOrder.Map.t;
  typeBounds : (string list * obligation list) StringOrder.Map.t;
  (* A type declared with the same content as another, to that other. *)
  sameTypes : string StringOrder.Map.t;
}

val empty : t
val merge : t -> t -> t
