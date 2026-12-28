(* HeapLayout.ml - Layout and sizing rules shared by the native heap emitters. *)

let wordBytes = 8
let alignment = 8
let smallClassCount = 1024
let maxSmallBlockBytes = smallClassCount * alignment
let maxSmallPayloadBytes = maxSmallBlockBytes - wordBytes
let largeListHeadOffset = smallClassCount * wordBytes

let fitsSmallPayload payloadBytes =
  payloadBytes >= 0 && payloadBytes < maxSmallBlockBytes

let fixedBlockBytes =
  (* Allocation sizes are computed with the emitters' 32-bit arithmetic. *)
  let padding = Int32.of_int (wordBytes + alignment - 1) in
  let mask = Int32.of_int (-alignment) in
  fun payloadBytes -> Int32.(logand (add (of_int payloadBytes) padding) mask)

let freeBlockNextOffset = 0
let freeBlockSizeOffset = freeBlockNextOffset + wordBytes
let freeBlockHeaderBytes = freeBlockSizeOffset + wordBytes

(* Free blocks of at least this size are candidates for page discard. *)
let pageDiscardThresholdBytes = 65536

(* Recycled sizes must fit in the signed 32-bit operands used by x64. *)
let maxRecyclableBufferBytes = 0x7FFF0000L

(* Start-up halves this virtual reservation until the OS grants it. *)
let arenaReserveBytes = 0x1_0000_0000L
