(* Immutable source-checking state: symbol allocation and flexible type constraints. *)
type owner = Function of AST.functionId | Value of string | Entry
type t

val create : owner -> CheckedAST.symbols -> t
val markEarlyReturn : AST.bindingId -> t -> t

val returnScope :
  AST.bindingId -> AST.semanticType -> CheckedAST.expr -> t -> CheckedAST.expr

val functionValue : CheckedAST.expr -> t -> (AST.functionId * bool) option

val bindFunctionValue :
  AST.bindingId -> explicitTypeArgs:bool -> CheckedAST.expr -> t -> t

val symbols : t -> CheckedAST.symbols
val withInferredTypes : from:t -> t -> t
val resolve : t -> AST.semanticType -> AST.semanticType
val isFlexible : t -> AST.semanticType -> bool
val resolveExpression : t -> CheckedAST.expr -> CheckedAST.expr
val constrain : AST.semanticType -> AST.semanticType -> t -> (t, string) result
val requireOperator : AST.binOp -> AST.semanticType -> t -> (t, string) result
val requireSignedInteger : AST.semanticType -> t -> t
val validateOperator : AST.binOp -> AST.semanticType -> (unit, string) result

val checkInteger :
  AST.semanticType option -> int64 -> t -> (AST.semanticType * t, string) result

val hasPendingInteger : t -> AST.semanticType -> bool
val hasPendingIntegerInType : t -> AST.semanticType -> bool
val defaultRelatedIntegers : AST.semanticType list -> t -> t

val requireTrait :
  TraitCatalog.obligation list ->
  TraitCatalog.obligation ->
  t ->
  (t, string) result

val validateTraits : t -> (t, string) result
val defaultIntegers : t -> (t, string) result
val defaultOperands : t -> (t, string) result

val freshenType :
  StringOrder.Set.t -> AST.semanticType -> t -> AST.semanticType * t

val allocateBinding : string -> t -> AST.bindingId * t
val internFunction : string -> t -> AST.functionId * t
val internType : string -> t -> AST.typeId * t
val internField : string -> string -> int -> t -> AST.fieldId * t
val internConstructor : string -> string -> int -> t -> AST.constructorId * t
val nextBindingOrdinal : t -> int
