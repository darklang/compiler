(* HeapLayout.mli - Layout and sizing rules shared by the native heap emitters. *)

val alignment : int
val maxSmallBlockBytes : int
val maxSmallPayloadBytes : int
val largeListHeadOffset : int

val fitsSmallPayload : int -> bool
(** Whether a fixed, word-aligned payload uses a small class. *)

val fixedBlockBytes : int -> int32
(** Aligned allocation size including the reference count word. *)

val freeBlockNextOffset : int
val freeBlockSizeOffset : int
val freeBlockHeaderBytes : int
val pageDiscardThresholdBytes : int
val maxRecyclableBufferBytes : int64
val arenaReserveBytes : int64
