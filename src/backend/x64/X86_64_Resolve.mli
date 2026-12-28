type fixup = { patchOffset : int; nextInstrOffset : int; targetLabel : string }

type resolveResult = {
  machineCode : bytes;
  labelPositions : int StringOrder.Map.t;
  deferredFixups : fixup list;
}

val requireLabelPosition :
  string -> int StringOrder.Map.t -> (int, string) result

val patchRel32 : bytes -> int -> int -> unit
val collectStringPool : X86_64.instr list -> LiteralPool.stringPool

val dataLabelOffsets :
  ?os:Platform.os ->
  int ->
  int ->
  LiteralPool.stringPool ->
  int StringOrder.Map.t

val resolveAndEncode :
  ?os:Platform.os -> X86_64.instr list -> (resolveResult, string) result

(* Encoding templates are copied before fixups; the encoder may reuse buffers. *)
val resolveAndEncodeWith :
  ?os:Platform.os ->
  (X86_64.instr -> bytes) ->
  X86_64.instr list ->
  (resolveResult, string) result

val patchDataLabels :
  resolveResult ->
  int StringOrder.Map.t ->
  int ->
  (resolveResult, string) result
