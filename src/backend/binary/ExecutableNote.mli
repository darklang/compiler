(* ExecutableNote.mli - Embed a caller's note in a finished executable, and read it back. *)

(** [image] with [note] embedded: an ELF `.note.darklang` note, or a Mach-O
    `__TEXT,__darklang` section. Code and loaded addresses do not move. *)
val embed : bytes -> string -> (bytes, string) result

(** The note [embed] put in [image], if there is one. *)
val read : bytes -> string option
