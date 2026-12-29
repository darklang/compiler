(* Check source replacement contracts and run the selected bodies with the
   standard library already prepared by the host test runner. *)
open Dark_compiler
module C = CompilationContexts
module O = CompilerOptions
module Selection = SourceSelection
module P = NameSyntax.SourceUnitPurpose

let ( let* ) = Result.bind
let reasons = [ "interpreter-intrinsic"; "runtime-reflection" ]

let select ?(supplements = []) original replacement =
  let* upstream = SourceInventory.parse ~reasons original in
  let* compiler = SourceInventory.parse ~reasons replacement in
  let* selected =
    Selection.choose ~roots:[ "upstream.dark" ] ~supplements
      ~sources:[ ("upstream.dark", upstream); ("compiler.dark", compiler) ]
  in
  let* _ = Selection.check selected in
  Ok selected

let expectError text = function
  | Error message when Text.contains message text -> Ok ()
  | Error message -> Error ("Expected " ^ text ^ ", got: " ^ message)
  | Ok _ -> Error ("Expected failure: " ^ text)

let original =
  {|module Example
type Count = Int64
// @compiler replace: compiler.dark#Box reason=interpreter-intrinsic
type Box<'a> = { value: 'a }
// @compiler replace: compiler.dark#seed reason=interpreter-intrinsic
val seed = 1s64
// @compiler replace: compiler.dark#decode reason=interpreter-intrinsic
let decode (input: Count) : Int64 = Missing.interpreterIntrinsic(input)
// @compiler excluded: runtime-reflection
let reflect () : Int64 = Missing.reflection ()
test retained = Missing.testBody ()
|}

let replacement =
  {|module Example
type Box<'b> = { value: 'b }
val seed = 2s64
let __increment (input: Int64) : Int64 = input + seed
let decode (input: Int64) : Int64 = __increment(input)
|}

let testSupplements () =
  let* supplemented =
    select ~supplements:[ "compiler.dark" ] original
      (replacement
     ^ "\n\
        let compilerOnly () : Int64 = decode(seed)\n\
        let reflect () : Int64 = 42s64")
  in
  let check expression =
    let* entry = WrittenParsing.parse Validation.Script expression in
    WrittenChecking.checkSourceUnits true false
      (List.map snd supplemented.Selection.units @ [ entry ])
  in
  let* _ = check "Example.compilerOnly ()" in
  expectError "Unknown function or value" (check "Example.reflect ()")

let testContracts () =
  let generic body =
    "module Example\n\
     // @compiler replace: compiler.dark#identity reason=interpreter-intrinsic\n\
     let identity<'a> (value: 'a) : 'a = " ^ body
  in
  let* _ =
    select
      (generic "Missing.intrinsic(value)")
      "module Example\nlet identity<'b> (value: 'b) : 'b = value"
  in
  let* () =
    expectError "contract mismatch"
      (select
         (generic "Missing.intrinsic(value)")
         "module Example\nlet identity (value: Int64) : Int64 = value")
  in
  let* () =
    expectError "contract mismatch"
      (select
         "module Example\n\
          // @compiler replace: compiler.dark#f reason=interpreter-intrinsic\n\
          let f (x: Int64) : Int64 = 1s64"
         "module Example\nlet f (x: Int64) : Bool = true")
  in
  let* () =
    expectError "contract mismatch"
      (select
         "module Example\n\
          // @compiler replace: compiler.dark#Box reason=interpreter-intrinsic\n\
          type Box = { value: Int64 }"
         "module Example\ntype Box = { renamed: Int64 }")
  in
  (* Both initializers resolve the selected declarations in their own module. *)
  let valueReplacement value =
    select
      {|module Example
let initial () : Int64 = 1s64
// @compiler replace: compiler.dark#seed reason=interpreter-intrinsic
val seed = initial ()|}
      ("module Example\nval seed = " ^ value)
  in
  let* _ = valueReplacement "initial () + 1s64" in
  let* () = expectError "contract mismatch" (valueReplacement "true") in
  expectError "Cannot establish upstream val contract"
    (select
       "module Example\n\
        // @compiler replace: compiler.dark#seed reason=interpreter-intrinsic\n\
        val seed = Missing.intrinsic ()"
       "module Example\nval seed = true")

let testInvalidReplacements () =
  let* () =
    expectError "Missing replacement"
      (select
         "module Example\n\
          // @compiler replace: compiler.dark#missing \
          reason=interpreter-intrinsic\n\
          let decode () : Int64 = 1s64"
         replacement)
  in
  let* () =
    expectError "preserve public identity"
      (select
         "module Other\n\
          // @compiler replace: compiler.dark#decode \
          reason=interpreter-intrinsic\n\
          let decode (x: Int64) : Int64 = 1s64"
         replacement)
  in
  expectError "concrete unannotated"
    (select
       "module Example\n\
        // @compiler replace: compiler.dark#decode reason=interpreter-intrinsic\n\
        let decode (x: Int64) : Int64 = Missing.original(x)"
       "module Example\n\
        // @compiler replace: upstream.dark#decode reason=interpreter-intrinsic\n\
        let decode (x: Int64) : Int64 = x")

let testExcludedTrait () =
  let* blocked =
    select
      "module Example\n\
       trait Inspect<'a> =\n\
      \  // @compiler excluded: runtime-reflection\n\
      \  let inspect (value: 'a) : String\n\
       let ordinary () : Int64 = 1s64"
      ""
  in
  let* () =
    expectError "runtime-reflection"
      (Selection.require blocked "Example.Inspect")
  in
  let* _ =
    WrittenChecking.checkSourceUnits true false
      (List.map snd blocked.Selection.units)
  in
  Ok ()

let testExecution stdlib () =
  let* selected = select original replacement in
  let* () =
    expectError "runtime-reflection"
      (Selection.require selected "Example.reflect")
  in
  let* () = Selection.require selected "Example.decode" in
  let* ordered =
    select ~supplements:[ "compiler.dark" ]
      "module Ready\n\
       // @compiler replace: compiler.dark#read reason=interpreter-intrinsic\n\
       let read () : Int64 = Missing.intrinsic ()"
      "module Ready\nval constant = 42s64\nlet read () : Int64 = constant"
  in
  let units =
    List.map snd (selected.Selection.units @ ordered.Selection.units)
  in
  let* _ = WrittenChecking.checkSourceUnits true false units in
  let* entry =
    WrittenParsing.parse Validation.Script
      "if Example.decode(5s64) == 7s64 && Ready.read () == 42s64 then 42s64 \
       else Builtin.crash(\"Wrong replacement\")"
  in
  let trees =
    List.map Validation.ValidatedSourceFile.toWrittenTypes (units @ [ entry ])
  in
  let sources =
    List.mapi
      (fun index _ ->
        {
          C.name = "replacement-" ^ string_of_int index;
          purpose = P.Library;
          source = "";
        })
      units
    @ [ { C.name = "entry"; purpose = P.Executable; source = "" } ]
  in
  let request : C.compileRequest =
    {
      C.context = C.StdlibOnly stdlib;
      mode = O.TestExpression;
      sources = NonEmptyList.fromList sources;
      allowInternal = true;
      verbosity = 0;
      options = O.defaultOptions;
      packageValues = C.emptyPackageValueCatalog;
      packageManager = None;
      passTimingRecorder = None;
      codegenProfile = None;
    }
  in
  let report = CompilerLibrary.compileWritten request trees in
  let* binary = report.O.result in
  let* output = E2ETestRunner.executeBinaryForTarget report.O.target binary in
  if output.O.exitCode = 0 && String.trim output.O.stdout = "42" then Ok ()
  else
    Error
      (Printf.sprintf "Expected 42, got exit %d, stdout %S, stderr %S"
         output.O.exitCode output.O.stdout output.O.stderr)

let tests stdlib =
  [
    ("supplements respect exclusions", testSupplements);
    ("replacements preserve public contracts", testContracts);
    ( "replacement targets must exist and preserve identity",
      testInvalidReplacements );
    ("an excluded trait member blocks the trait", testExcludedTrait);
    ( "selected replacements execute with their dependencies",
      testExecution stdlib );
  ]
