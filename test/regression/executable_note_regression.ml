(* Executable-note regression: a note embedded in an ELF or Mach-O executable
   reads back, and the code and everything the loader reads stay where they were. *)
open Dark_compiler

let fail message = Crash.crash ("Executable note: " ^ message)
let check condition message = if not condition then fail message
let u16 bytes offset = Bytes.get_uint16_le bytes offset
let u32 bytes offset = Int32.to_int (Bytes.get_int32_le bytes offset)
let u64 bytes offset = Int64.to_int (Bytes.get_int64_le bytes offset)

let embed image note =
  match ExecutableNote.embed image note with
  | Ok embedded -> embedded
  | Error message -> fail message

let readsBack image note =
  check (ExecutableNote.read image = None) "a fresh image has no note";
  let embedded = embed image note in
  check (ExecutableNote.read embedded = Some note) "the note reads back";
  embedded

(* An ELF image keeps every byte the loader reads: the header up to the section
   fields, the program headers, and the loaded segment. *)
let checkElf image note =
  let embedded = readsBack image note in
  let loaded = 64 + (56 * u16 image 56) in
  let segmentEnd = u64 image (64 + 32) in
  check (Bytes.sub image 0 40 = Bytes.sub embedded 0 40) "the ELF header's start is unchanged";
  check (Bytes.sub image 48 10 = Bytes.sub embedded 48 10) "the program header fields are unchanged";
  check
    (Bytes.sub image loaded (segmentEnd - loaded) = Bytes.sub embedded loaded (segmentEnd - loaded))
    "the loaded segment is unchanged";
  embedded

(* The same for an ELF32 image (linux-armv7). *)
let checkElf32 image note =
  let embedded = readsBack image note in
  let loaded = 52 + (32 * u16 image 44) in
  let segmentEnd = u32 image (52 + 16) in
  check (Bytes.sub image 0 32 = Bytes.sub embedded 0 32) "the ELF32 header's start is unchanged";
  check (Bytes.sub image 36 10 = Bytes.sub embedded 36 10) "the ELF32 program header fields are unchanged";
  check
    (Bytes.sub image loaded (segmentEnd - loaded) = Bytes.sub embedded loaded (segmentEnd - loaded))
    "the ELF32 loaded segment is unchanged";
  check (u16 embedded 48 = u16 image 48 + 1) "ELF32 sections are kept beside the note";
  embedded

let machOCommandsEnd image = 32 + u32 image 20

let machOCodeOffset image =
  (* LC_MAIN's entry offset is where the code starts *)
  let rec find remaining offset =
    if remaining = 0 then fail "no LC_MAIN"
    else if Bytes.get_int32_le image offset = 0x80000028l then u64 image (offset + 8)
    else find (remaining - 1) (offset + u32 image (offset + 4))
  in
  find (u32 image 16) 32

(* (fileoff, filesize) of the named segment *)
let machOSegment image name =
  let rec find remaining offset =
    if remaining = 0 then fail ("no " ^ name)
    else if u32 image offset = 0x19 && Bytes.sub_string image (offset + 8) (String.length name) = name
    then (u64 image (offset + 40), u64 image (offset + 48))
    else find (remaining - 1) (offset + u32 image (offset + 4))
  in
  find (u32 image 16) 32

let checkMachO image note =
  let embedded = readsBack image note in
  let code = machOCodeOffset image in
  check (machOCodeOffset embedded = code) "the entry point does not move";
  check (u32 embedded 16 = u32 image 16) "no load command is added";
  check (u32 embedded 20 = u32 image 20 + 80) "the load commands grow by one section header";
  check (machOCommandsEnd embedded + 16 <= code) "codesign still has room for LC_CODE_SIGNATURE";
  let textOffset, textSize = machOSegment embedded "__TEXT" in
  check (fst (machOSegment embedded "__LINKEDIT") = textOffset + textSize) "__LINKEDIT follows __TEXT";
  check (textSize mod 0x4000 = 0) "__TEXT still ends on a page";
  check (Bytes.length embedded >= textOffset + textSize) "the file holds all of __TEXT";
  (* the two instructions below *)
  check (Bytes.sub image code 8 = Bytes.sub embedded code 8) "the code is where it was";
  embedded

let () =
  let note = "darkc 97241c7\ndark a6d7780\nentry Me.Tools.wc 3fa9c1d2\n" in
  let instructions = [| 0xd503201fl; 0xd65f03c0l |] in
  let pools = (LiteralPool.emptyStringPool, LiteralPool.emptyFloatPool) in
  let arm64Elf =
    Backend_Arm64_Binary_Generation_ELF.createExecutableWithPools instructions (fst pools)
      (snd pools) false
  in
  ignore (checkElf arm64Elf note);
  let code = Bytes.of_string "\x90\x90\xc3" in
  let x64 =
    Binary_Generation_ELF_X86_64.createExecutableWithPools code (fst pools) (snd pools) false 0
  in
  let withSymbols = Binary_Generation_ELF_X86_64.withFunctionSymbols x64 3 [ ("_start", 0) ] in
  let embedded = checkElf withSymbols note in
  check (u16 embedded 60 = u16 withSymbols 60 + 1) "existing sections are kept beside the note";
  let machO =
    Binary_Generation_MachO.createExecutableWithPools instructions (fst pools) (snd pools) false
  in
  ignore (checkMachO machO note);
  (match ARMv7Emit.emitBinary [ Symbolic.RET ] with
  | Ok armv7 -> ignore (checkElf32 armv7 note)
  | Error message -> fail message);
  (* a note bigger than __TEXT's last page grows the segment, and __LINKEDIT moves after it *)
  ignore (checkMachO machO (String.make 40000 'n'));
  print_endline "Executable notes read back, and nothing the loader reads moves"
