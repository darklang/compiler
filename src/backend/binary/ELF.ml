(* Assemble Linux ELF64 executables and their function symbols. *)

type machineCode =
  | ARM64 of int32 array
  | X86_64 of { bytes : bytes; entryOffset : int }

let elfHeaderSize = 64
let programHeaderSize = 56
let codeFileOffset = elfHeaderSize + programHeaderSize
let baseAddress = 0x400000L
let codeVAddr = Int64.add baseAddress (Int64.of_int codeFileOffset)
let align8 size = (size + 7) land lnot 7
let dataStart codeSize = align8 (codeFileOffset + codeSize)

(* Write the ELF header and the single PT_LOAD header. The zero-filled image
   already contains the reserved fields and the empty section table fields. *)
let writeHeaders image ~machine ~entryOffset ~imageSize ~enableLeakCheck =
  Bytes.blit_string "\127ELF\002\001\001" 0 image 0 7;
  Bytes.set_uint16_le image 16 2;
  (* ET_EXEC *)
  Bytes.set_uint16_le image 18 machine;
  Bytes.set_int32_le image 20 1l;
  (* EV_CURRENT *)
  Bytes.set_int64_le image 24 (Int64.add codeVAddr (Int64.of_int entryOffset));
  Bytes.set_int64_le image 32 (Int64.of_int elfHeaderSize);
  Bytes.set_uint16_le image 52 elfHeaderSize;
  Bytes.set_uint16_le image 54 programHeaderSize;
  Bytes.set_uint16_le image 56 1;
  let segment = elfHeaderSize in
  Bytes.set_int32_le image segment 1l;
  (* PT_LOAD *)
  Bytes.set_int32_le image (segment + 4) (if enableLeakCheck then 7l else 5l);
  (* PF_R | PF_X, plus PF_W for the counter *)
  Bytes.set_int64_le image (segment + 16) baseAddress;
  Bytes.set_int64_le image (segment + 24) baseAddress;
  Bytes.set_int64_le image (segment + 32) (Int64.of_int imageSize);
  Bytes.set_int64_le image (segment + 40) (Int64.of_int imageSize);
  Bytes.set_int64_le image (segment + 48) 0x1000L

(*
   Append a symbol table naming each function, with the section headers that
   point at it, after the loaded segment. The loader ignores sections, so the
   running program is unchanged; perf and gdb can name compiled functions.
   Function offsets are relative to the beginning of machine code.
   Populate the loaded image directly in the final allocation.
*)
let createWithFunctionSymbols ~codeAlignment ~imageSize ~codeSize functions
    writeLoadedImage =
  let sorted =
    List.sort (fun (a, x) (b, y) -> compare (x, a) (y, b)) functions
  in
  let rec sized = function
    | (name, offset) :: ((_, next) :: _ as rest) ->
        (name, offset, next - offset) :: sized rest
    | [ (name, offset) ] -> [ (name, offset, codeSize - offset) ]
    | [] -> []
  in
  let symbols = sized sorted in
  let strtab = Buffer.create 4096 in
  Buffer.add_char strtab '\000';
  let symtab = Buffer.create (24 * (List.length symbols + 1)) in
  Buffer.add_string symtab (String.make 24 '\000');
  List.iter
    (fun (name, offset, size) ->
      Buffer.add_int32_le symtab (Int32.of_int (Buffer.length strtab));
      Buffer.add_string strtab name;
      Buffer.add_char strtab '\000';
      (* STB_GLOBAL, STT_FUNC; defined in section 1 (.text). *)
      Buffer.add_char symtab (Char.chr 0x12);
      Buffer.add_char symtab '\000';
      Buffer.add_uint16_le symtab 1;
      Buffer.add_int64_le symtab (Int64.add codeVAddr (Int64.of_int offset));
      Buffer.add_int64_le symtab (Int64.of_int size))
    symbols;
  let shstrtab = "\000.text\000.symtab\000.strtab\000.shstrtab\000" in
  let symtabOffset = align8 imageSize in
  let strtabOffset = symtabOffset + Buffer.length symtab in
  let shstrtabOffset = strtabOffset + Buffer.length strtab in
  let headersOffset = align8 (shstrtabOffset + String.length shstrtab) in
  let headers = Buffer.create (64 * 5) in
  let section name typ flags addr offset size link info align entsize =
    Buffer.add_int32_le headers (Int32.of_int name);
    Buffer.add_int32_le headers (Int32.of_int typ);
    Buffer.add_int64_le headers (Int64.of_int flags);
    Buffer.add_int64_le headers addr;
    Buffer.add_int64_le headers (Int64.of_int offset);
    Buffer.add_int64_le headers (Int64.of_int size);
    Buffer.add_int32_le headers (Int32.of_int link);
    Buffer.add_int32_le headers (Int32.of_int info);
    Buffer.add_int64_le headers (Int64.of_int align);
    Buffer.add_int64_le headers (Int64.of_int entsize)
  in
  section 0 0 0 0L 0 0 0 0 0 0;
  section 1 1 6 codeVAddr codeFileOffset codeSize 0 0 codeAlignment 0;
  section 7 2 0 0L symtabOffset (Buffer.length symtab) 3 1 8 24;
  section 15 3 0 0L strtabOffset (Buffer.length strtab) 0 0 1 0;
  section 23 3 0 0L shstrtabOffset (String.length shstrtab) 0 0 1 0;
  let result = Bytes.make (headersOffset + Buffer.length headers) '\000' in
  writeLoadedImage result;
  Bytes.blit (Buffer.to_bytes symtab) 0 result symtabOffset
    (Buffer.length symtab);
  Bytes.blit (Buffer.to_bytes strtab) 0 result strtabOffset
    (Buffer.length strtab);
  Bytes.blit_string shstrtab 0 result shstrtabOffset (String.length shstrtab);
  Bytes.blit (Buffer.to_bytes headers) 0 result headersOffset
    (Buffer.length headers);
  (* e_shoff, e_shentsize, e_shnum, e_shstrndx *)
  Bytes.set_int64_le result 40 (Int64.of_int headersOffset);
  Bytes.set_uint16_le result 58 64;
  Bytes.set_uint16_le result 60 5;
  Bytes.set_uint16_le result 62 4;
  result

let createExecutable ?functionSymbols machineCode
    (stringPool : LiteralPool.stringPool) (floatPool : LiteralPool.floatPool)
    ~enableLeakCheck =
  let machine, codeAlignment, codeSize, entryOffset, writeCode =
    match machineCode with
    | ARM64 words ->
        ( 183,
          4,
          Array.length words * 4,
          0,
          fun image ->
            Array.iteri
              (fun index word ->
                Bytes.set_int32_le image (codeFileOffset + (index * 4)) word)
              words )
    | X86_64 { bytes; entryOffset } ->
        let codeSize = Bytes.length bytes in
        ( 62,
          1,
          codeSize,
          entryOffset,
          fun image -> Bytes.blit bytes 0 image codeFileOffset codeSize )
  in
  let floatStart = dataStart codeSize in
  let stringStart = floatStart + LiteralPool.floatPoolSize floatPool in
  let dataEnd = stringStart + LiteralPool.stringPoolSize stringPool in
  let imageSize =
    if enableLeakCheck then RuntimeDataLayout.elfCounterOffset dataEnd + 8
    else dataEnd
  in
  let writeLoadedImage image =
    writeHeaders image ~machine ~entryOffset ~imageSize ~enableLeakCheck;
    writeCode image;
    Array.iteri
      (fun index value ->
        Bytes.set_int64_le image
          (floatStart + (index * 8))
          (Int64.bits_of_float value))
      floatPool.LiteralPool.floats;
    let _ =
      Array.fold_left
        (fun offset (value, length) ->
          Bytes.set_int64_le image offset Int64.max_int;
          Bytes.set_int64_le image (offset + 8) (Int64.of_int length);
          Bytes.blit_string value 0 image (offset + 16) length;
          offset + LiteralPool.stringEntrySize length)
        stringStart stringPool.LiteralPool.strings
    in
    ()
  in
  match functionSymbols with
  | Some symbols ->
      createWithFunctionSymbols ~codeAlignment ~imageSize ~codeSize symbols
        writeLoadedImage
  | None ->
      let image = Bytes.make imageSize '\000' in
      writeLoadedImage image;
      image

let tryWriteAllBytes path bytes =
  Result.map_error
    (fun message ->
      "Failed to write ELF executable to " ^ path ^ ": " ^ message)
    (try
       Out_channel.with_open_bin path (fun channel ->
           Out_channel.output_bytes channel bytes);
       Ok ()
     with exn -> Error (Printexc.to_string exn))

let tryAddUserExecute path =
  try
    let permissions = (Unix.stat path).Unix.st_perm in
    Unix.chmod path (permissions lor 0o100);
    Ok ()
  with exn ->
    Error
      ("Failed to make ELF executable " ^ path ^ ": " ^ Printexc.to_string exn)

(*
   Write bytes to file (Linux - no code signing needed)
*)
let writeToFile path bytes =
  match tryWriteAllBytes path bytes with
  | Error err -> Error err
  | Ok () -> tryAddUserExecute path
