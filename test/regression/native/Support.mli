(* Native regression process and file helpers. *)
val require : bool -> string -> unit
val contains : string -> string -> bool
val read : string -> string
val write : string -> string -> unit
val lines : string -> string list
val temporary : (unit -> unit) -> unit

val run :
  ?timeout:int ->
  ?input:string ->
  ?code:int ->
  string ->
  string list ->
  string * string

val stdoutOf : ?timeout:int -> ?input:string -> string -> string list -> string
val libraryPath : string
val compilerInputs : string list
val dark : ?code:int -> string -> string list -> string * string
val compile : string -> string list -> string -> string -> string

type program = Source of string * string | Expression of string * string

val batch :
  ?code:int -> string -> string list -> program list -> string * string

val stop : int -> unit
val wait : int -> Unix.process_status
val await : int -> string -> (unit -> 'a option) -> 'a
