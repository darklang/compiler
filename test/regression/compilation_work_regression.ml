(* Verify the public compilation report distinguishes requests, production
   and reuse, including two invocations from exactly the same source. *)
[@@@warning "-42"]

open Dark_compiler
module W = CompilationWork
module S = SpecializationIdentity

let require condition message = if not condition then failwith message

let readReport report =
  let path = Filename.temp_file "compilation-work" ".json" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
      W.write report path;
      Yojson.Safe.from_file path)

let () =
  let report = W.create (Platform.ARM64Backend Platform.LinuxARM64) in
  let flags = ARM64CodeGenTypes.defaultOptions in
  let entry = LIR.Label "entry" in
  let block = { LIR.label = entry; instrs = []; terminator = LIR.Ret } in
  let body : LIR.functionDef =
    {
      LIR.id = AST.namedFunctionId "run";
      LIR.name = "run";
      LIR.typedParams = [];
      LIR.cfg = { LIR.entry; LIR.blocks = LIR.LabelMap.singleton entry block };
      LIR.stackSize = 0;
      LIR.usedCalleeSaved = [];
      LIR.codegenFacts = None;
    }
  in
  W.native W.LibraryBody (W.start report W.NativeLibrary) flags body;
  let first = W.start report (W.Program "cases.e2e") in
  let second = W.start report (W.Program "cases.e2e") in
  let known = ("id", [ AST.TInt64 ]) in
  let requests = S.SpecSet.of_list [ known; ("id", [ AST.TBool ]) ] in
  W.requests first (S.SpecMap.singleton known "id_i64") requests;
  W.nativeLink first flags body;
  W.nativeLink second flags body;
  W.native W.DifferentSymbols second flags body;
  let json = readReport report in
  let open Yojson.Safe.Util in
  match (member "units" json, member "products" json) with
  | `List [ _; a; b ], `List [ row ] ->
      require
        (member "available" a = `List [ `String "id_i64" ]
        && member "missing" a
           = `List [ `String (S.specName "id" [ AST.TBool ]) ]
        && member "missing" b = `List [])
        "Requests from different program invocations were conflated";
      require
        (member "produced" row = `Int 2
        && member "links" row = `Int 2
        && member "producerIds" row = `List [ `Int 0; member "id" b ]
        && member "id" a <> member "id" b)
        "A reused link was counted as a new translation";
      let reasons = member "translations" row in
      require
        (member "libraryBody" reasons = `Int 1
        && member "differentSymbols" reasons = `Int 1)
        "The report lost a translation reason"
  | _ -> failwith "Expected three invocations sharing one function product"
