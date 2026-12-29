(* declaration_report.mli - Write the same declaration inventory during pinning and reporting. *)
open Dark_compiler

type row = string * string * CompilerAnnotations.disposition

val isDeclaration : SourceSelection.node -> bool
val rows : string -> SourceInventory.source -> row list
val write : string -> row list -> unit
