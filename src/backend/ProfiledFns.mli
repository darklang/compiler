(* ProfiledFns.mli - Which compiled fns a --profile build counts, and their rows' names. *)
type fnKind = Package | Builtin | Lambda
type fnInfo = { name : string; kind : fnKind }

(* Whether a compiled fn is counted, and how its rows are labelled. *)
val isProfiled : string -> bool
val kindOf : string -> fnKind

(* The input name of the slice that starts after a fn that reads stdin. *)
val inputReaders : (string * string) list
val jsonEscape : string -> string

(* One record per fn, in id order: an eight-byte header (text length in the
   low half, kind in the high half), then the row's opening text. *)
val namesBlob : fnInfo list -> string
