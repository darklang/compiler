(* Optional accounting for one serial compilation run. *)
type t

val create : Platform.target -> t
val ssa : t -> string -> SSAANF.functionDef list -> unit
val allocated : t -> string -> LIR.functionDef list -> unit
val linked : t -> string -> LIR.functionDef list -> unit

val native :
  t -> string -> ARM64CodeGenTypes.codeGenOptions -> LIR.functionDef -> unit

val nativeLink :
  t -> string -> ARM64CodeGenTypes.codeGenOptions -> LIR.functionDef -> unit

val write : t -> string -> unit
