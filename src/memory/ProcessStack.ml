(* ProcessStack.ml - Sizes of the stack that a Linux executable's _start maps for itself. *)

(* Address space only: pages cost memory once recursion touches them. *)
let reserveBytes = 0x1_0000_0000L
let minimumBytes = 0x100_0000L
let guardBytes = 0x10_0000
