(* Sizes of the stack that a Linux executable's _start maps for itself. *)

val reserveBytes : int64
(** First size tried; each refused mapping halves it. *)

val minimumBytes : int64
(** Below this, the program keeps the stack the kernel gave it. *)

val guardBytes : int
(** Inaccessible bytes under the stack, so running off its end faults. *)
