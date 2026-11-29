val createExecutableWithPools :
  bytes ->
  LiteralPool.stringPool ->
  LiteralPool.floatPool ->
  bool ->
  int ->
  bytes

val withFunctionSymbols : bytes -> int -> (string * int) list -> bytes
