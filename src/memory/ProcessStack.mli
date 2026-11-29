(* Sizes of the stack that a Linux executable's _start maps for itself. *)

val reserveBytes : int64
(** First size tried; each refused mapping halves it. *)

val minimumBytes : int64
(** Below this, the program keeps the stack the kernel gave it. *)

val guardBytes : int
(** Inaccessible bytes under the stack, so running off its end faults. *)

val signalStackBytes : int
(** The overflow handler's own stack, mapped just under the guard. *)

val overflowMessage : string
(** Printed when recursion reaches the guard; the interpreter's wording. *)
