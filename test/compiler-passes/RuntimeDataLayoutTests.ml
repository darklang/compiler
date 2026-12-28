[@@@warning "-4-42"]

(* RuntimeDataLayoutTests.ml - ELF relocation/image agreement for writable counters. *)
open Dark_compiler

type testResult = (unit, string) result

let checkCounter image offset =
  if offset mod 65536 <> 0 then Error "Writable ELF counter shares a code page"
  else if Bytes.length image <> offset + 8 then
    Error "Counter relocation disagrees with ELF image extent"
  else if
    String.exists
      (fun value -> value <> '\000')
      (Bytes.sub_string image offset (Bytes.length image - offset))
  then Error "ELF counter is not initialized to zero"
  else Ok ()

let checkArm64 stringLength () =
  let strings =
    LiteralPool.createStringPool (List.to_seq [ String.make stringLength 'x' ])
  in
  let code = [| 0xd65f03c0l |] in
  (* RET; only data layout is under test. *)
  let labels =
    ARM64_Encoding.computeLeakCounterLabel Platform.Linux
      (ELF.dataStart 4 + LiteralPool.stringPoolSize strings)
  in
  let image =
    ELF.createExecutable (ELF.ARM64 code) strings LiteralPool.emptyFloatPool
      ~enableLeakCheck:true
  in
  match StringOrder.Map.find_opt Symbolic.leakCounterLabelName labels with
  | Some offset -> checkCounter image offset
  | None -> Error "ARM64 counter relocation is absent"

let checkX86 stringLength () =
  let strings =
    LiteralPool.createStringPool (List.to_seq [ String.make stringLength 'x' ])
  in
  let code = Bytes.of_string "\195" in
  (* RET; only data layout is under test. *)
  let labels = X86_64_Resolve.dataLabelOffsets (Bytes.length code) strings in
  let image =
    ELF.createExecutable
      (ELF.X86_64 { bytes = code; entryOffset = 0 })
      strings LiteralPool.emptyFloatPool ~enableLeakCheck:true
  in
  match StringOrder.Map.find_opt "_leak_count" labels with
  | Some offset -> checkCounter image offset
  | None -> Error "x86 counter relocation is absent"

let tests =
  List.concat_map
    (fun length ->
      [
        ( Printf.sprintf "ARM64 counter relocation after %d string bytes" length,
          checkArm64 length );
        ( Printf.sprintf "x86 counter relocation after %d string bytes" length,
          checkX86 length );
      ])
    [ 0; 4090; 16380; 65530 ]
