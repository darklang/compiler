(* LoopEntryReturn.mli - Split an empty-loop return from a native frame. *)
type t = {
  test : LIR.physReg;
  result : LIR.physReg;
  blocks : LIR.basicBlock list;
}

(* On success the caller must return [result] when [test] is zero before
   emitting its prologue, then lower [blocks] in the supplied order. *)
val split : Platform.arch -> LIR.basicBlock list -> t option
