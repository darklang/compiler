(* CompilationMemo.mli - Typed, owner-scoped memo tables for immutable compiler products. *)
type ('key, 'value) t

val create :
  hash:('key -> int) -> equal:('key -> 'key -> bool) -> ('key, 'value) t

val getOrCompute : ('key, 'value) t -> 'key -> (unit -> 'value) -> 'value
val hits : ('key, 'value) t -> int
val misses : ('key, 'value) t -> int
val count : ('key, 'value) t -> int

(* Drop all entries and run all future requests directly. *)
val dispose : ('key, 'value) t -> unit
