(* Package inventories shared between E2E tests and the local HTTP peer. *)
module M : Map.S with type key = string

val rows : string -> string -> Yojson.Safe.t list
val responses : Yojson.Safe.t list -> string option M.t
val offline : string -> string -> Dark_compiler.PackageManager.config
