(*
   Binary_Generation_ELF_X86_64.ml - ELF Binary Generation (Pass 8, x64 backend)
   Generates a complete ELF64 executable from x86-64 machine code for Linux.
   Uses the shared Elf64Header / Elf64ProgramHeader types from Binary_ELF.ml.
   Machine code is passed as a byte array because x86-64 has variable-length
   instructions (1-15 bytes each).
*)
let add a b = Int32.to_int (Int32.add (Int32.of_int a) (Int32.of_int b))
let sub a b = Int32.to_int (Int32.sub (Int32.of_int a) (Int32.of_int b))

(*
   Create an x86-64 ELF executable with float and string data.
   entryOffset: byte offset of _start within machineCode (default 0).
   Create float data (goes after code, before strings)
   Create string data
   ELF structures
   Load address - typical for user-space programs
   Code starts right after headers
*)
let createExecutableWithPools machineCode stringPool floatPool enableLeakCheck
    entryOffset =
  let floatBytes =
    Backend_Arm64_Binary_Generation_ELF.createFloatData floatPool
  in
  let stringBytes =
    Backend_Arm64_Binary_Generation_ELF.createStringData stringPool
  in
  let dataStart = add (add 120 (Bytes.length machineCode)) 7 land lnot 7 in
  let dataBytes =
    let floatAndStringBytes = Bytes.cat floatBytes stringBytes in
    if enableLeakCheck then
      let leakBytes = Bytes.make 8 '\000' in
      let leakStart =
        sub
          (RuntimeDataLayout.elfCounterOffset
             (add dataStart (Bytes.length floatAndStringBytes)))
          dataStart
      in
      let leakPadding =
        Bytes.make (sub leakStart (Bytes.length floatAndStringBytes)) '\000'
      in
      Bytes.concat Bytes.empty [ floatAndStringBytes; leakPadding; leakBytes ]
    else floatAndStringBytes
  in
  let codeSize = Int64.of_int (Bytes.length machineCode) in
  let dataSize = Int64.of_int (Bytes.length dataBytes) in
  let elfHeaderSize = 64L in
  let programHeaderSize = 56L in
  let numProgramHeaders = 1 in
  let baseVAddr = 0x400000L in
  let codeFileOffset =
    Int64.add elfHeaderSize
      (Int64.mul (Int64.of_int numProgramHeaders) programHeaderSize)
  in
  let entryVAddr =
    Int64.add (Int64.add baseVAddr codeFileOffset) (Int64.of_int entryOffset)
  in
  let header : ELF.elf64Header =
    {
      ELF.ident = ELF.createIdent ();
      typ = ELF.et_EXEC;
      machine = ELF.em_X86_64;
      version = 1l;
      entry = entryVAddr;
      phOff = elfHeaderSize;
      shOff = 0L;
      flags = 0l;
      ehSize = Int64.to_int elfHeaderSize;
      phEntSize = Int64.to_int programHeaderSize;
      phNum = numProgramHeaders;
      shEntSize = 0;
      shNum = 0;
      shStrNdx = 0;
    }
  in
  let alignedDataOffset =
    Int64.logand
      (Int64.add (Int64.add codeFileOffset codeSize) 7L)
      (Int64.lognot 7L)
  in
  let alignmentPadding =
    Int64.sub alignedDataOffset (Int64.add codeFileOffset codeSize)
  in
  let segmentFileSize =
    Int64.add
      (Int64.add (Int64.add codeFileOffset codeSize) alignmentPadding)
      dataSize
  in
  let segmentMemSize = segmentFileSize in
  let segmentFlags =
    if enableLeakCheck then Int32.logor (Int32.logor ELF.pf_R ELF.pf_W) ELF.pf_X
    else Int32.logor ELF.pf_R ELF.pf_X
  in
  let codeSegment : ELF.elf64ProgramHeader =
    {
      ELF.typ = ELF.pt_LOAD;
      flags = segmentFlags;
      offset = 0L;
      vAddr = baseVAddr;
      pAddr = baseVAddr;
      fileSize = segmentFileSize;
      memSize = segmentMemSize;
      align = 0x1000L;
    }
  in
  let binary : ELF.elfBinary =
    {
      ELF.header;
      programHeaders = [ codeSegment ];
      machineCode;
      stringData = dataBytes;
    }
  in
  Backend_Arm64_Binary_Generation_ELF.serializeElf binary

(*
   Append a symbol table naming each function, with the section headers that
   point at it, after the loaded segment. The loader ignores sections, so the
   running program is unchanged; perf and gdb can name compiled functions.
   functions: (name, offset within machineCode), any order.
*)
let withFunctionSymbols image codeSize functions =
  let codeFileOffset = 64 + 56 in
  let codeVAddr = Int64.add 0x400000L (Int64.of_int codeFileOffset) in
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
  let u16 buffer value =
    Buffer.add_bytes buffer
      (Backend_Arm64_Binary_Generation_ELF.uint16ToBytes value)
  in
  let u32 buffer value =
    Buffer.add_bytes buffer
      (Backend_Arm64_Binary_Generation_ELF.uint32ToBytes value)
  in
  let u64 buffer value =
    Buffer.add_bytes buffer
      (Backend_Arm64_Binary_Generation_ELF.uint64ToBytes value)
  in
  Buffer.add_string symtab (String.make 24 '\000');
  List.iter
    (fun (name, offset, size) ->
      u32 symtab (Int32.of_int (Buffer.length strtab));
      Buffer.add_string strtab name;
      Buffer.add_char strtab '\000';
      (* STB_GLOBAL, STT_FUNC; defined in section 1 (.text). *)
      Buffer.add_char symtab (Char.chr 0x12);
      Buffer.add_char symtab '\000';
      u16 symtab 1;
      u64 symtab (Int64.add codeVAddr (Int64.of_int offset));
      u64 symtab (Int64.of_int size))
    symbols;
  let shstrtab = "\000.text\000.symtab\000.strtab\000.shstrtab\000" in
  let align8 value = (value + 7) land lnot 7 in
  let symtabOffset = align8 (Bytes.length image) in
  let strtabOffset = symtabOffset + Buffer.length symtab in
  let shstrtabOffset = strtabOffset + Buffer.length strtab in
  let headersOffset = align8 (shstrtabOffset + String.length shstrtab) in
  let headers = Buffer.create (64 * 5) in
  let section name typ flags addr offset size link info align entsize =
    u32 headers (Int32.of_int name);
    u32 headers (Int32.of_int typ);
    u64 headers (Int64.of_int flags);
    u64 headers addr;
    u64 headers (Int64.of_int offset);
    u64 headers (Int64.of_int size);
    u32 headers (Int32.of_int link);
    u32 headers (Int32.of_int info);
    u64 headers (Int64.of_int align);
    u64 headers (Int64.of_int entsize)
  in
  section 0 0 0 0L 0 0 0 0 0 0;
  section 1 1 6 codeVAddr codeFileOffset codeSize 0 0 1 0;
  section 7 2 0 0L symtabOffset (Buffer.length symtab) 3 1 8 24;
  section 15 3 0 0L strtabOffset (Buffer.length strtab) 0 0 1 0;
  section 23 3 0 0L shstrtabOffset (String.length shstrtab) 0 0 1 0;
  let result = Bytes.make (headersOffset + Buffer.length headers) '\000' in
  Bytes.blit image 0 result 0 (Bytes.length image);
  Bytes.blit (Buffer.to_bytes symtab) 0 result symtabOffset
    (Buffer.length symtab);
  Bytes.blit (Buffer.to_bytes strtab) 0 result strtabOffset
    (Buffer.length strtab);
  Bytes.blit_string shstrtab 0 result shstrtabOffset (String.length shstrtab);
  Bytes.blit (Buffer.to_bytes headers) 0 result headersOffset
    (Buffer.length headers);
  (* e_shoff, e_shentsize, e_shnum, e_shstrndx *)
  Bytes.blit
    (Backend_Arm64_Binary_Generation_ELF.uint64ToBytes
       (Int64.of_int headersOffset))
    0 result 40 8;
  Bytes.blit
    (Backend_Arm64_Binary_Generation_ELF.uint16ToBytes 64)
    0 result 58 2;
  Bytes.blit (Backend_Arm64_Binary_Generation_ELF.uint16ToBytes 5) 0 result 60 2;
  Bytes.blit (Backend_Arm64_Binary_Generation_ELF.uint16ToBytes 4) 0 result 62 2;
  result
