(* ARM64Profile.mli - Generate the runtime of a profiled Linux ARM64 executable (--profile). *)

(* After a profiled fn's prologue. *)
val entryHook : int -> Symbolic.instr list

(* Before a profiled fn's epilogue or tail call. *)
val exitHook : Symbolic.instr list

(* After the entry hook of a fn in [ProfiledFns.inputReaders]. *)
val inputHook : string -> Symbolic.instr list

(* Before and after a read syscall whose descriptor is in X0: a read of stdin
   blocks outside the clock. The label must be unique. *)
val readHooks : string -> Symbolic.instr list * Symbolic.instr list

(* Before the process exits; preserves every register. *)
val finishHook : Symbolic.instr list

(* In _start, after the heap is set up. *)
val startHook : Symbolic.instr list

(* Count heap allocation: a constant size, or the size in a register. *)
val allocConstant : int -> Symbolic.instr list
val allocRegister : Symbolic.reg -> Symbolic.instr list

(* The routines the hooks call. [fns] is in id order. *)
val genRuntime :
  directory:string ->
  commit:string ->
  ProfiledFns.fnInfo list ->
  Symbolic.instr list
