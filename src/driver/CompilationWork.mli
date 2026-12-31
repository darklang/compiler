(* Optional accounting for one serial compilation run. *)
type t
type producer

type translation =
  | LibraryBody
  | NoMatchingLibrary
  | MissingBody
  | DifferentBody
  | DifferentSymbols

type origin =
  | Library
  | PreparedInput
  | Specialization of string
  | Preamble of string
  | Package
  | Program of string
  | NativeLibrary

val create : Platform.target -> t
val start : t -> origin -> producer

val requests :
  producer ->
  SpecializationIdentity.specRegistry ->
  SpecializationIdentity.SpecSet.t ->
  unit

val ssa : producer -> SSAANF.functionDef list -> unit
val allocated : producer -> LIR.functionDef list -> unit
val linked : producer -> LIR.functionDef list -> unit

val native :
  translation ->
  producer ->
  ARM64CodeGenTypes.codeGenOptions ->
  LIR.functionDef ->
  unit

val nativeLink :
  producer -> ARM64CodeGenTypes.codeGenOptions -> LIR.functionDef -> unit

val write : t -> string -> unit
