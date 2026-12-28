(* Build Linux ELF64 executables from encoded instructions. *)

type machineCode =
  | ARM64 of int32 array
  | X86_64 of { bytes : bytes; entryOffset : int }

val codeFileOffset : int

(* Start of the literal pools given the size of the encoded instructions. *)
val dataStart : int -> int

(* Each function symbol's offset is relative to the beginning of machine code. *)
val createExecutable :
  ?functionSymbols:(string * int) list ->
  machineCode ->
  LiteralPool.stringPool ->
  LiteralPool.floatPool ->
  enableLeakCheck:bool ->
  bytes

val writeToFile : string -> bytes -> (unit, string) result
