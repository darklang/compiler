(* X64Profile.mli - Generate the runtime of a profiled x64 executable (--profile). *)
type fnKind = ProfiledFns.fnKind = Package | Builtin | Lambda
type fnInfo = ProfiledFns.fnInfo = { name : string; kind : fnKind }

(* Whether a compiled fn is counted, and how its rows are labelled. *)
val isProfiled : string -> bool
val kindOf : string -> fnKind

(* The input name of the slice that starts after a fn that reads stdin. *)
val inputReaders : (string * string) list

(* After a profiled fn's prologue; R11 is preserved. *)
val entryHook : int -> X86_64.instr list

(* Before a profiled fn's epilogue or tail call. *)
val exitHook : X86_64.instr list

(* After the entry hook of a fn in [inputReaders]. *)
val inputHook : string -> X86_64.instr list

(* Before and after a read syscall whose descriptor is in RDI: a read of
   stdin blocks outside the clock. *)
val readHooks : unit -> X86_64.instr list * X86_64.instr list

(* Before the process exits; preserves every register. *)
val finishHook : unit -> X86_64.instr list

(* In _start, after the heap is set up. *)
val startHook : unit -> X86_64.instr list

(* Count heap allocation: a constant size, or the size in a register. *)
val allocConstant : int -> X86_64.instr list
val allocRegister : X86_64.reg -> X86_64.instr list

(* The routines the hooks call. [fns] is in id order. *)
val genRuntime :
  directory:string -> commit:string -> fnInfo list -> X86_64.instr list
