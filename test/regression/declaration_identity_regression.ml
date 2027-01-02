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

(* The checker and the compiler can both add helpers to the same parent.
   Combining their declarations must work regardless of which fork is longer. *)
let () =
  let _, base = C.internFunction "Shared.root" (C.emptySymbols ()) in
  let a, left = C.internFunction "Left.first" base in
  let b, left = C.internFunction "Left.second" left in
  let c, right = C.internFunction "Right.only" base in
  let check merged =
    require
      (C.functionsAddedSince (Some right) merged =
         [ (a, "Left.first"); (b, "Left.second") ]
       && C.functionsAddedSince (Some left) merged = [ (c, "Right.only") ])
      "A fork lost or repeated declarations";
    require
      (C.tryFindFunctionId "Left.first" merged = Some a
      && C.functionName b merged = Some "Left.second"
      && C.tryFindFunctionId "Right.only" merged = Some c)
      "A function disappeared from one side of the merged catalog"
  in
  check (C.includeAllocatedFunctionNames right left);
  check (fst (C.composeDeclaredTopLevels left right []));
  let conflict = C.registerGeneratedFunction "Right.collision" b right in
  match C.composeDeclaredTopLevels conflict left [] with
  | exception Failure message
    when Text.contains message "Left.second"
         && Text.contains message "Right.collision" ->
      ()
  | _ -> failwith "A collision between independent forks was accepted"

(* Inserting a closure in another declaration must not rename an existing one. *)
let closureIds source =
  let get = function Ok x -> x | Error message -> failwith message in
  let ast = get (WrittenParsing.parse Validation.Script source) in
  let _, program = get (WrittenChecking.checkSourceUnits false true [ ast ]) in
  let records, variants =
    LiftFunctions.prepareLambdaLiftBaseTypes StringOrder.Map.empty
      StringOrder.Map.empty
  in
  let catalog : LiftFunctions.functionCatalog =
    {
      LiftFunctions.comparedParameters = FunctionIdMap.empty;
      params = FunctionIdMap.empty;
      returnTypes = FunctionIdMap.empty;
      genericDefs = FunctionIdMap.empty;
    }
  in
  let lifted =
    get (LiftFunctions.liftLambdasInProgram records variants catalog program)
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
  let a = closureIds (first ^ "first(1s64)")
  and b = closureIds (second ^ "second(1s64)") in
  let both = closureIds (second ^ first ^ "first(1s64)") in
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
    D.buildLiteralClones StringOrder.Map.empty [ (original, "pad", patterns) ]
    |> List.map (fun (clone : D.literalClone) -> clone.D.cloneId)
  in
  let positive, negative = (pattern 0., pattern (-0.)) in
  let groups = [ (original, "pad", [ positive; negative ]) ] in
  (match D.buildLiteralClones StringOrder.Map.empty groups with
  | first :: _ ->
      let name = first.D.cloneName in
      let occupied = StringOrder.Map.singleton name (AST.namedFunctionId name) in
      require
        (D.buildLiteralClones occupied groups = [])
        "A literal clone shadowed an existing declaration"
  | [] -> failwith "No literal clones for distinct signed zeros");
  match (ids [ positive; negative ], ids [ negative; positive ]) with
  | [ a; b ], [ c; d ] when a <> b && a = d && b = c -> ()
  | _ -> failwith "A literal clone's ID changed when its call frequency changed"

(* An unconstrained element type survives into both generic calls. Checking
   another function first must not change either specialization's identity. *)
let emptyListInstances prefix body =
  let get = function Ok x -> x | Error message -> failwith message in
  let source =
    prefix
    ^ "let choose(flag: Bool, xs: List<'a>) : List<'a> = if flag then xs \
       else []\n"
    ^ "let isEmpty (xs: List<'a>) : Bool = match xs with | [] -> true | _ -> \
       false\n" ^ body
  in
  let ast = get (WrittenParsing.parse Validation.Script source) in
  let _, program = get (WrittenChecking.checkSourceUnits false true [ ast ]) in
  let definitions = SpecializationIdentity.extractGenericFuncDefs program in
  let specialized, _ =
    get
      (Monomorphization.monomorphizeWithGenericFuncDefs
         ~available:SpecializationIdentity.SpecMap.empty definitions program)
  in
  C.programTopLevels specialized
  |> List.filter_map (function
    | C.FunctionDef f
      when String.starts_with ~prefix:"choose_" f.C.name
           || String.starts_with ~prefix:"isEmpty_" f.C.name ->
        Some f.C.id
    | C.FunctionDef _ | C.TypeDef _ | C.ValueDef _ | C.Expression _ -> None)
  |> List.sort AST.compareFunctionId

let () =
  let check expected body =
    let ordinary = emptyListInstances "" body in
    let imported =
      emptyListInstances "let helper (x: Int64) : Int64 = x\n" body
    in
    require
      (List.length (List.sort_uniq AST.compareFunctionId ordinary) = expected)
      "Missing or aliased open generic instances";
    require (ordinary = imported)
      "An unrelated binding changed the IDs of open generic instances"
  in
  check 2
    "let caller (flag: Bool) : Bool = isEmpty(choose(flag, []))\ncaller(true)";
  check 4
    ("let flag (x: Bool) : Bool = x\n"
   ^ "val answer = isEmpty(choose(flag(true), []))\n"
   ^ "answer && isEmpty(choose(flag(false), []))")

(* A client asks for one inherited instance directly and through a generic
   wrapper. A different type argument must still produce a distinct identity. *)
let () =
  let module S = SpecializationIdentity in
  let get = function Ok x -> x | Error message -> failwith message in
  let source =
    "let identity(x: 'a) : 'a = x\n" ^ "let wrap(x: 'a) : 'a = identity(x)\n"
    ^ "wrap(1s64)"
  in
  let ast = get (WrittenParsing.parse Validation.Script source) in
  let _, program = get (WrittenChecking.checkSourceUnits false true [ ast ]) in
  let definitions = S.extractGenericFuncDefs program in
  let key = ("identity", [ AST.TInt64 ]) in
  let library =
    get
      (Monomorphization.specializeFromSpecs (C.programSymbols program)
         definitions (S.SpecSet.singleton key))
  in
  let extend requests =
    get
      (Monomorphization.specializeFromSpecs ~available:library.S.specRegistry
         library.S.symbols definitions
         (S.SpecSet.of_list requests))
  in
  let requests = [ ("wrap", [ AST.TInt64 ]); ("identity", [ AST.TBool ]) ] in
  let check result =
    let ids =
      List.map (fun artifact -> artifact.S.func.C.id) result.S.specializedFuncs
      |> List.sort AST.compareFunctionId
    in
    let expected =
      List.map
        (fun (name, args) -> AST.namedFunctionId (S.specName name args))
        requests
      |> List.sort AST.compareFunctionId
    in
    require
      (S.SpecSet.is_empty result.S.externalSpecs)
      "An inherited instance became an unresolved external";
    require
      (S.SpecMap.cardinal result.S.specRegistry = 3)
      "Extending a specialization registry lost an instance";
    require (ids = expected) "Client and library do not own disjoint instances"
  in
  check (extend requests);
  check (extend (key :: requests))

(* Adding an enum with the same case name preserves the existing enum's
   native tag and checked constructor identity. *)
let () =
  let get = function Ok x -> x | Error message -> failwith message in
  let check extra =
    let source = "type Rule = Allow | Deny\n" ^ extra ^ "Rule.Allow" in
    let ast = get (WrittenParsing.parse Validation.Script source) in
    let _, program =
      get (WrittenChecking.checkSourceUnits false true [ ast ])
    in
    C.programSymbols program
  in
  let case owner symbols =
    match C.tryFindConstructorId owner "Allow" symbols with
    | None -> failwith ("Missing case " ^ owner ^ ".Allow")
    | Some id -> id
  in
  let left = check "" and right = check "type Other = Allow | Reject\n" in
  let a = case "Rule" left and b = case "Rule" right in
  let other = case "Other" right in
  require (a <> other) "Two owners share a constructor ID";
  let tag id symbols =
    match C.constructorTag id symbols with
    | Some tag -> tag
    | None -> failwith "Missing constructor layout"
  in
  require (tag a left = 0) "The first case did not use tag zero";
  require
    (tag a left = tag b right)
    "An unrelated enum changed the existing constructor tag";
  require (tag other right = tag b right) "Two enums cannot reuse tag zero";
  require (a = b) "An unrelated enum changed the checked constructor ID";
  let intoRight, _ = C.composeTopLevels left right [] in
  let intoLeft, _ = C.composeTopLevels right left [] in
  require
    (tag a intoRight = tag b right && tag b intoLeft = tag a left)
    "Importing a checked case changed its native tag"
