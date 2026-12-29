(* LoweringCode.mli - Compose checked lowering operations and their continuations. *)
type t

type 'a handlers = {
  let_ : ANF.tempId * ANF.cExpr * t -> 'a;
  return : ANF.atom -> 'a;
  jump : ANF.tempId * ANF.atom -> 'a;
  branch : ANF.atom * t * t -> 'a;
  join : ANF.typedParam * t * t -> 'a;
}

type definition = {
  id : AST.functionId;
  name : string;
  typedParams : ANF.typedParam list;
  returnType : AST.semanticType;
  returnOwnership : ANF.returnOwnership;
  body : t;
}

val emit : 'a handlers -> t -> 'a
val let_ : ANF.tempId * ANF.cExpr * t -> t
val return : ANF.atom -> t
val jump : ANF.tempId * ANF.atom -> t
val branch : ANF.atom * t * t -> t
val join : ANF.typedParam * t * t -> t
val isSupportedJoinArgumentType : AST.semanticType -> bool
val bindReturns : t -> (ANF.atom -> t) -> t
val wrapBindings : (ANF.tempId * ANF.cExpr) list -> t -> t

val returnsToTypedJumps :
  ANF.tempId -> AST.semanticType -> t -> ANF.varGen -> t * ANF.varGen

val jumpsTo : ANF.tempId -> t -> int
val replaceJumps : ANF.tempId -> t -> t -> t
val isSmall : int -> t -> bool
