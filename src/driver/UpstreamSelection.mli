(* UpstreamSelection.mli - Resolve the current library against the upstream graph. *)
type checked = {
  program : CheckedAST.program;
  environment : WrittenChecking.environment;
  testHelpers : StringOrder.Set.t;
}

val isTestFile : string -> bool

(* The second result supplies the pinning report only. *)
val check :
  graph:UpstreamGraph.t ->
  roots:string list ->
  supplements:string list ->
  (string * SourceInventory.source) list ->
  (checked * (unit -> (string * SourceInventory.source) list), string) result
