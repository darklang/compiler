(* ExecutableNote.ml - Embed a caller's note in a finished executable, and read it back.
   The note is opaque bytes; darkc never reads it. Embedding moves no code and
   changes no loaded address, so the executable runs as it would without one.
   - ELF: an SHT_NOTE section `.note.darklang` (owner "Darklang", type 1) after
     the image, beside any section headers already there.
   - Mach-O: a `__TEXT,__darklang` section. Its 80-byte header goes in the
     padding the generator leaves after the load commands, so the code does not
     move; its bytes go inside the __TEXT segment, so `codesign` covers them. *)

let noteOwner = "Darklang"
let noteType = 1
let elfSectionName = ".note.darklang"
let machOSectionName = "__darklang"
let shtNote = 7
let shtStrtab = 3
let lcSegment64 = 0x19

(* LC_CODE_SIGNATURE is 16 bytes, and codesign adds it after the load commands. *)
let codesignRoom = 16
let u16 bytes offset = Bytes.get_uint16_le bytes offset
let u32 bytes offset = Int32.to_int (Bytes.get_int32_le bytes offset)
let u64 bytes offset = Int64.to_int (Bytes.get_int64_le bytes offset)
let set16 bytes offset value = Bytes.set_uint16_le bytes offset value

let set32 bytes offset value =
  Bytes.set_int32_le bytes offset (Int32.of_int value)

let set64 bytes offset value =
  Bytes.set_int64_le bytes offset (Int64.of_int value)

let align n value = (value + n - 1) land lnot (n - 1)

let padded n text =
  let bytes = Bytes.make (align n (String.length text)) '\000' in
  Bytes.blit_string text 0 bytes 0 (String.length text);
  bytes

(* namesz, descsz, type, then the owner and the note, each padded to 4 *)
let elfNote note =
  let header = Bytes.create 12 in
  set32 header 0 (String.length noteOwner + 1);
  set32 header 4 (String.length note);
  set32 header 8 noteType;
  Bytes.concat Bytes.empty
    [ header; padded 4 (noteOwner ^ "\000"); padded 4 note ]

(* Where ELF64 and ELF32 (e_ident class 1) keep the fields used here. *)
type elfLayout = {
  shoff : int;
  shentsize : int;
  shnum : int;
  shstrndx : int;
  header : int;
  shOffset : int;
  shSize : int;
  shAlign : int;
  word : bytes -> int -> int;
  setWord : bytes -> int -> int -> unit;
}

let elf64 =
  {
    shoff = 40;
    shentsize = 58;
    shnum = 60;
    shstrndx = 62;
    header = 64;
    shOffset = 24;
    shSize = 32;
    shAlign = 48;
    word = u64;
    setWord = set64;
  }

let elf32 =
  {
    shoff = 32;
    shentsize = 46;
    shnum = 48;
    shstrndx = 50;
    header = 40;
    shOffset = 16;
    shSize = 20;
    shAlign = 32;
    word = u32;
    setWord = set32;
  }

let elfLayoutOf image = if Bytes.get image 4 = '\001' then elf32 else elf64

let elfSectionHeader layout ~name ~typ ~offset ~size ~alignment =
  let header = Bytes.make layout.header '\000' in
  set32 header 0 name;
  set32 header 4 typ;
  layout.setWord header layout.shOffset offset;
  layout.setWord header layout.shSize size;
  layout.setWord header layout.shAlign alignment;
  header

(* The image's section headers and the index of their name table, if it has any. *)
let elfSections layout image =
  let shoff = layout.word image layout.shoff
  and shnum = u16 image layout.shnum in
  if shoff = 0 || shnum = 0 then None
  else
    Some
      ( List.init shnum (fun i ->
            Bytes.sub image (shoff + (i * layout.header)) layout.header),
        u16 image layout.shstrndx )

let elfName strings header =
  let start = u32 header 0 in
  match Bytes.index_from_opt strings start '\000' with
  | Some stop -> Bytes.sub_string strings start (stop - start)
  | None -> ""

let embedElf image note =
  let layout = elfLayoutOf image in
  let headers, strtabIndex, strings =
    match elfSections layout image with
    | Some (headers, index) ->
        let table = List.nth headers index in
        ( headers,
          index,
          Bytes.sub_string image
            (layout.word table layout.shOffset)
            (layout.word table layout.shSize) )
    | None ->
        (* the null section, and a name table that names itself *)
        ( [
            Bytes.make layout.header '\000';
            elfSectionHeader layout ~name:1 ~typ:shtStrtab ~offset:0 ~size:0
              ~alignment:1;
          ],
          1,
          "\000.shstrtab\000" )
  in
  let noteName = String.length strings in
  let strings = strings ^ elfSectionName ^ "\000" in
  let body = elfNote note in
  let noteOffset = align 8 (Bytes.length image) in
  let stringsOffset = noteOffset + Bytes.length body in
  let headersOffset = align 8 (stringsOffset + String.length strings) in
  let headers =
    List.mapi
      (fun i header ->
        if i = strtabIndex then (
          let header = Bytes.copy header in
          layout.setWord header layout.shOffset stringsOffset;
          layout.setWord header layout.shSize (String.length strings);
          header)
        else header)
      headers
    @ [
        elfSectionHeader layout ~name:noteName ~typ:shtNote ~offset:noteOffset
          ~size:(Bytes.length body) ~alignment:4;
      ]
  in
  let result =
    Bytes.make (headersOffset + (layout.header * List.length headers)) '\000'
  in
  Bytes.blit image 0 result 0 (Bytes.length image);
  Bytes.blit body 0 result noteOffset (Bytes.length body);
  Bytes.blit_string strings 0 result stringsOffset (String.length strings);
  List.iteri
    (fun i header ->
      Bytes.blit header 0 result
        (headersOffset + (layout.header * i))
        layout.header)
    headers;
  layout.setWord result layout.shoff headersOffset;
  set16 result layout.shentsize layout.header;
  set16 result layout.shnum (List.length headers);
  set16 result layout.shstrndx strtabIndex;
  result

let readElf image =
  let layout = elfLayoutOf image in
  match elfSections layout image with
  | None -> None
  | Some (headers, index) ->
      let table = List.nth headers index in
      let strings =
        Bytes.sub image
          (layout.word table layout.shOffset)
          (layout.word table layout.shSize)
      in
      headers
      |> List.find_opt (fun header ->
          u32 header 4 = shtNote && elfName strings header = elfSectionName)
      |> Option.map (fun header ->
          let offset = layout.word header layout.shOffset in
          let namesz = u32 image offset and descsz = u32 image (offset + 4) in
          Bytes.sub_string image (offset + 12 + align 4 namesz) descsz)

(* The offset of each load command, in order. *)
let loadCommands image =
  let rec walk remaining offset acc =
    if remaining = 0 then List.rev acc
    else walk (remaining - 1) (offset + u32 image (offset + 4)) (offset :: acc)
  in
  walk (u32 image 16) 32 []

let isSegment name image offset =
  u32 image offset = lcSegment64
  && Bytes.sub_string image (offset + 8) 16
     = name ^ String.make (16 - String.length name) '\000'

let sectionsOf image segment =
  List.init (u32 image (segment + 64)) (fun i -> segment + 72 + (80 * i))

let embedMachO image note =
  let commands = loadCommands image in
  match List.find_opt (isSegment "__TEXT" image) commands with
  | None -> Error "no __TEXT segment"
  | Some text ->
      let sections = sectionsOf image text in
      let codeOffset =
        List.fold_left
          (fun lowest s -> min lowest (u32 image (s + 48)))
          max_int sections
      in
      let commandsEnd = 32 + u32 image 20 in
      if commandsEnd + 80 + codesignRoom > codeOffset then
        Error "no room after the load commands for the note's section header"
      else
        let textSize = u64 image (text + 48) in
        let sectionsEnd =
          List.fold_left
            (fun last s -> max last (u32 image (s + 48) + u64 image (s + 40)))
            0 sections
        in
        let noteOffset = align 8 sectionsEnd in
        (* __TEXT ends on a 16 KiB page; it grows by pages when the note needs it *)
        let grownSize =
          max textSize (align 0x4000 (noteOffset + String.length note))
        in
        let growth = grownSize - textSize in
        let insertAt = text + 72 + (80 * List.length sections) in
        let result = Bytes.make (Bytes.length image + growth) '\000' in
        Bytes.blit image 0 result 0 insertAt;
        Bytes.blit image insertAt result (insertAt + 80) (commandsEnd - insertAt);
        Bytes.blit image codeOffset result codeOffset (textSize - codeOffset);
        Bytes.blit image textSize result grownSize
          (Bytes.length image - textSize);
        Bytes.blit_string note 0 result noteOffset (String.length note);
        let header = Bytes.make 80 '\000' in
        Bytes.blit_string machOSectionName 0 header 0
          (String.length machOSectionName);
        Bytes.blit_string "__TEXT" 0 header 16 6;
        set64 header 32
          (u64 image (text + 24) + noteOffset - u64 image (text + 40));
        set64 header 40 (String.length note);
        set32 header 48 noteOffset;
        set32 header 52 3;
        Bytes.blit header 0 result insertAt 80;
        set32 result 20 (u32 image 20 + 80);
        set32 result (text + 4) (u32 image (text + 4) + 80);
        set32 result (text + 64) (List.length sections + 1);
        set64 result (text + 32) (u64 image (text + 32) + growth);
        set64 result (text + 48) grownSize;
        (* the segments after __TEXT in the file (__LINKEDIT) move with it *)
        List.iter
          (fun offset ->
            let moved = if offset > text then offset + 80 else offset in
            if
              moved <> text
              && u32 result moved = lcSegment64
              && u64 result (moved + 40) >= textSize
            then (
              set64 result (moved + 24) (u64 result (moved + 24) + growth);
              set64 result (moved + 40) (u64 result (moved + 40) + growth)))
          commands;
        Ok result

let readMachO image =
  loadCommands image
  |> List.find_opt (isSegment "__TEXT" image)
  |> Option.map (sectionsOf image)
  |> Option.map
       (List.find_opt (fun s ->
            Bytes.sub_string image s 16
            = machOSectionName
              ^ String.make (16 - String.length machOSectionName) '\000'))
  |> Option.join
  |> Option.map (fun s ->
      Bytes.sub_string image (u32 image (s + 48)) (u64 image (s + 40)))

let isElf image =
  Bytes.length image >= 52 && Bytes.sub_string image 0 4 = "\127ELF"

let isMachO image =
  Bytes.length image >= 32 && Bytes.get_int32_le image 0 = 0xfeedfacfl

let embed image note =
  if isElf image then Ok (embedElf image note)
  else if isMachO image then embedMachO image note
  else Error "not an ELF or Mach-O executable"

let read image =
  if isElf image then readElf image
  else if isMachO image then readMachO image
  else None
