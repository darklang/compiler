(* Select upstream declarations together with the compiler's supplements. *)
type checked = {
  program : CheckedAST.program;
  environment : WrittenChecking.environment;
}

type selection = {
  sources : (string * SourceInventory.source) list;
  checked : checked;
  testHelpers : StringOrder.Set.t;
}

(* Resolve replacements and reject unsupported imports until the entire
   selection, including test helpers, type checks and satisfies its contracts. *)
val compute :
  roots:string list ->
  supplements:string list ->
  (string * SourceInventory.source) list ->
  (selection, string) result

(* Check the application scope without the test helpers. *)
val application :
  roots:string list ->
  supplements:string list ->
  selection ->
  (selection, string) result
