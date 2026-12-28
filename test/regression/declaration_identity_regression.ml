(* Exercise declaration identity across independent checks and catalog forks. *)
[@@@warning "-42"]

open Dark_compiler
module C = CheckedAST

let require condition message = if not condition then failwith message

let () =
  let base = C.emptySymbols () in
  let common = "Darklang.Stdlib.Int64.toString" in
  let ordinary, left = C.internFunction common base in
  let helper, right = C.internFunction "Upstream.Tests.helper" base in
  let imported, right = C.internFunction common right in
  require (ordinary = imported)
    "An unrelated test helper shifted the stdlib function ID";
  require (ordinary <> helper) "Two independent declarations share an ID";
  let leftType, left = C.internType "Example.Left" left in
  let rightType, right = C.internType "Example.Right" right in
  let sameType, right = C.internType "Example.Left" right in
  require
    (leftType = sameType && leftType <> rightType)
    "Type identities depend on insertion order";
  let combined, _ = C.composeDeclaredTopLevels right left [] in
  require
    (C.functionName helper combined = Some "Upstream.Tests.helper")
    "A sibling catalog lost a function referenced only from a body";
  let leftField, left = C.internField "Example.Left" "value" 0 left in
  let rightField, right = C.internField "Example.Right" "value" 0 right in
  require (leftField <> rightField)
    "An identical field slot lost its declaring type";
  let combined, _ = C.composeTopLevels right left [] in
  require
    (C.typeName leftType combined = Some "Example.Left"
    && C.typeName rightType combined = Some "Example.Right")
    "Composition lost type metadata"

(* Inserting a closure in another declaration must not rename an existing one. *)
let closureIds source =
  let get = function Ok x -> x | Error message -> failwith message in
  let ast = get (WrittenParsing.parse Validation.Script source) in
  let _, program = get (WrittenChecking.checkSourceUnits false true [ ast ]) in
  let catalog : LiftFunctions.functionCatalog =
    {
      LiftFunctions.params = FunctionIdMap.empty;
      returnTypes = FunctionIdMap.empty;
      genericDefs = FunctionIdMap.empty;
    }
  in
  let lifted =
    get
      (LiftFunctions.liftLambdasInProgram StringOrder.Map.empty
         StringOrder.Map.empty catalog program)
  in
  List.filter_map
    (function
      | C.FunctionDef f when String.starts_with ~prefix:"__closure_" f.C.name ->
          Some f.C.id
      | C.FunctionDef _ | C.TypeDef _ | C.ValueDef _ | C.Expression _ -> None)
    (C.programTopLevels lifted)

let () =
  let first = "let first (x: Int64) : Int64 -> Int64 = fun y -> x + y\n" in
  let second = "let second (x: Int64) : Int64 -> Int64 = fun y -> x - y\n" in
  let a = closureIds (first ^ "first 1L")
  and b = closureIds (second ^ "second 1L") in
  let both = closureIds (second ^ first ^ "first 1L") in
  require
    (a <> [] && b <> [] && List.for_all (fun id -> not (List.mem id b)) a)
    "Closures in unrelated functions share an ID";
  require
    (List.for_all (fun id -> List.mem id both) (a @ b))
    "Inserting a sibling function renamed a lifted closure"

let () =
  let ordinary = AST.namedFunctionId "same" in
  let generated = AST.generatedFunctionId "same" in
  let ids =
    [
      AST.namedFunctionId "_start";
      AST.namedFunctionId "__dark_compiler_program_entry";
      ordinary;
      generated;
      AST.owningFunctionId ordinary;
      AST.owningFunctionId generated;
    ]
  in
  require
    (List.length
       (List.sort_uniq Int64.compare (List.map AST.functionIdValue ids))
    = 6)
    "Reserved, generated and owning entries share a numeric identity";
  let names = FunctionIdMap.addName ordinary "same" FunctionIdMap.empty in
  match FunctionIdMap.addName ordinary "other" names with
  | exception Failure message
    when Text.contains message "same" && Text.contains message "other" ->
      ()
  | _ -> failwith "A numeric collision silently replaced the first declaration"

let () =
  let module D = DirectCallFacts in
  let original = AST.namedFunctionId "pad" in
  let pattern value =
    [ (0, D.LiteralValue (D.FloatScalar (Int64.bits_of_float value))) ]
  in
  let ids patterns =
    D.buildLiteralClones StringOrder.Set.empty [ (original, "pad", patterns) ]
    |> List.map (fun (clone : D.literalClone) -> clone.D.cloneId)
  in
  let positive, negative = (pattern 0., pattern (-0.)) in
  match (ids [ positive; negative ], ids [ negative; positive ]) with
  | [ a; b ], [ c; d ] when a <> b && a = d && b = c -> ()
  | _ -> failwith "A literal clone's ID changed when its call frequency changed"
