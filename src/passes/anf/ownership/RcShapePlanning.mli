(* RcShapePlanning.mli - Select canonical representation shapes for ANF ownership decisions. *)
val outerShapeForType :
  RcTypeFacts.typeContext -> AST.semanticType -> MemoryModel.rcShape

val rcShapeForType :
  RcTypeFacts.typeContext -> AST.semanticType -> MemoryModel.rcShape

val rcMetadataForTypeAndShape :
  RcTypeFacts.typeContext ->
  AST.semanticType ->
  MemoryModel.rcShape ->
  MemoryModel.rcMetadata

val shapeNeedsManagedAliasRootPreservation :
  RcTypeFacts.typeContext -> AST.semanticType -> bool

val bindingNeedsAutomaticDec :
  RcTypeFacts.typeContext -> ANF.cExpr -> AST.semanticType -> bool

val cexprProducesNonRcSentinel : ANF.cExpr -> bool
