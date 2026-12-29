(* UpstreamSelection.mli - Apply the pinned declaration choices before type checking. *)
type checked = {
  program : CheckedAST.program;
  environment : WrittenChecking.environment;
  testHelpers : StringOrder.Set.t;
}

val isTestFile : string -> bool

(* Generated names use the implementation ordinal across all chosen sources,
   even when the caller only needs names from some files. *)
val implementations :
  (string -> bool) ->
  SourceSelection.node list ->
  SourceSelection.node StringOrder.Map.t

val check :
  roots:string list ->
  supplements:string list ->
  (string * SourceInventory.source) list ->
  (checked, string) result
