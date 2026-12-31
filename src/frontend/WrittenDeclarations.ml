(* Direct checked declarations and source-unit composition from WrittenDeclarations.ml. *)
open WrittenTypeSupport
module WT = WrittenTypes
module C = CheckedAST
module M = StringOrder.Map
module S = StringOrder.Set
module WS = WrittenSource

let bind = Result.bind
let map = Result.map

(* Declarations retained by a checked source batch for separately checked
   source units. The representation stays inside this direct checker. *)
type environment = Environment of globals * C.symbols

type expressionChecker =
  WrittenCheckingState.owner ->
  WrittenTypeSupport.globals ->
  WrittenTypeSupport.locals ->
  CheckedAST.symbols ->
  AST.semanticType option ->
  WrittenTypes.expr ->
  (AST.semanticType * CheckedAST.expr * CheckedAST.symbols, string) result

let includeAllocatedFunctions allocated (Environment (globals, symbols)) =
  Environment (globals, C.includeAllocatedFunctionNames allocated symbols)

let rememberUnavailableDeclarations unavailableDeclarations
    (Environment (globals, symbols)) =
  Environment ({ globals with unavailableDeclarations }, symbols)

let contractTypes (Environment (globals, _)) =
  globals.types, M.fold (fun name _ traits -> S.add name traits) globals.traits S.empty

let packageLocations (Environment (globals, _)) =
  let names =
    M.fold (fun name _ names -> S.add name names) globals.traits S.empty
  in
  List.fold_left
    (fun names implementation -> S.add implementation.packageLocation names)
    names globals.implementations

(* The standard library is checked as compiler source; this records which of
   its `__` names came from dark's own sources rather than darkc's. *)
let declareDarkInternals names (Environment (globals, symbols)) =
  let access = globals.internalAccess in
  Environment
    ( {
        globals with
        internalAccess =
          { access with darkDeclared = S.union names access.darkDeclared };
      },
      symbols )

(* A checked batch's own `__` declarations are dark's (user or package-server
   code), unless the name already belongs to a darkc intrinsic or the base
   environment: redeclaring one must not make the original reachable. *)
let[@warning "-4"] localDarkInternals (base : globals) items =
  let intrinsics = DarkStdlib.buildModuleRegistry () in
  List.filter_map
    (function
      | WS.Function (path, fn) -> Some (path @ [ fn.WT.name.WT.name ])
      | WS.Value (path, value) -> Some (path @ [ value.WT.name.WT.name ])
      | WS.Type (path, typ) -> Some (path @ [ typ.WT.name.WT.name ])
      | _ -> None)
    items
  |> List.filter (List.exists (String.starts_with ~prefix:"__"))
  |> List.map (String.concat ".")
  |> List.filter (fun name ->
      not
        (M.mem name intrinsics || M.mem name base.functions
       || M.mem name base.values || M.mem name base.types))
  |> S.of_list

(* Trait methods and implementation aliases can have more than one spelling.
   Drop aliases by their defining function, then rebuild the visible catalog. *)
let withoutDeclarations hidden (Environment (globals, symbols)) =
  let visible name = not (S.mem name hidden) in
  let keep name _ = visible name in
  let visibleFunction name (signature : functionSignature) =
    let outsideHiddenOwner name =
      match String.rindex_opt name '.' with
      | None -> true
      | Some dot -> visible (String.sub name 0 dot)
    in
    visible name && outsideHiddenOwner name
    &&
    match C.functionName signature.id symbols with
    | Some canonical -> visible canonical && outsideHiddenOwner canonical
    | None -> Crash.crash ("Missing declared function: " ^ name)
  in
  let functions = M.filter visibleFunction globals.functions in
  let values = M.filter keep globals.values in
  let item name _ names =
    let leaf =
      match String.rindex_opt name '.' with
      | None -> name
      | Some i -> String.sub name (i + 1) (String.length name - i - 1)
    in
    if S.mem leaf globals.itemNames then S.add leaf names else names
  in
  let access = globals.internalAccess in
  let globals =
    {
      globals with
      functions;
      values;
      unavailableDeclarations = M.filter keep globals.unavailableDeclarations;
      types = M.filter keep globals.types;
      traits = M.filter keep globals.traits;
      implementations =
        List.filter
          (fun (impl : traitImplementation) -> visible impl.identity)
          globals.implementations;
      itemNames = M.fold item functions (M.fold item values S.empty);
      internalAccess =
        { access with darkDeclared = S.diff access.darkDeclared hidden };
    }
  in
  let globals = { globals with functions = WrittenTraitSupport.functions globals } in
  Result.map
    (fun traits -> (Environment (globals, C.withTraitCatalog traits symbols), traits))
    (WrittenTraitSupport.catalog globals symbols)

let duplicate names =
  let rec loop seen = function
    | [] -> None
    | name :: rest ->
        if S.mem name seen then Some name else loop (S.add name seen) rest
  in
  loop S.empty names

(* Declaration validity belongs to the same source checker as body validity.
   Preserve rejection of malformed declarations after removing the AST checker. *)
let[@warning "-4"] validateTypes types =
  let colliding = collidingCaseNames types in
  let _, errors =
    M.fold
      (fun owner entry (tags, errors) ->
        match
            match duplicate entry.params with
            | Some name ->
                Error ("Duplicate type parameter: " ^ name ^ " in " ^ owner)
            | None -> (
                match entry.definition with
                | WT.TDRecord [] ->
                    Error
                      ("Record declaration must contain at least one field: "
                     ^ owner)
                | WT.TDEnum [] ->
                    Error
                      ("Enum declaration must contain at least one case: "
                     ^ owner)
                | WT.TDEnum cases -> (
                    let names =
                      List.map
                        (fun (_, (case : WT.enumCaseSyntax)) ->
                          snd case.WT.name)
                        cases
                    in
                    match duplicate names with
                    | Some name ->
                        Error
                          ("Duplicate constructor declaration: " ^ owner ^ "."
                         ^ name)
                    | None ->
                        List.fold_left
                          (fun result (index, name) ->
                            bind result (fun tags ->
                                let tag = caseTag colliding types owner name index in
                                let identity = owner ^ "." ^ name in
                                (* A hashed tag tells apart the cases that
                                   share a name (A.Error, B.Error), and the
                                   cases of one sum. Other cases never meet,
                                   so they may share a tag: with thousands of
                                   cases in 4094 slots, some do. *)
                                let keys =
                                  [ "case " ^ name ^ "#" ^ string_of_int tag;
                                    "type " ^ owner ^ "#" ^ string_of_int tag ]
                                in
                                if not (S.mem name colliding) then Ok tags
                                else
                                  match
                                    List.find_map
                                      (fun key ->
                                        match M.find_opt key tags with
                                        | Some existing when existing <> identity ->
                                            Some existing
                                        | _ -> None)
                                      keys
                                  with
                                  | Some existing ->
                                      Error
                                        ("Constructor identity collision "
                                       ^ string_of_int tag ^ ": " ^ existing
                                       ^ ", " ^ identity)
                                  | None ->
                                      Ok
                                        (List.fold_left
                                           (fun tags key -> M.add key identity tags)
                                           tags keys)))
                          (Ok tags)
                          (List.mapi (fun index name -> (index, name)) names))
                | _ -> Ok tags)
        with
        | Ok tags -> (tags, errors)
        | Error error -> (tags, (owner ^ ": " ^ error) :: errors))
      types (M.empty, [])
  in
  match errors with
  | [] -> Ok types
  | _ -> Error (String.concat "\n" (List.rev errors))

let[@warning "-4"] predeclareTypes items =
  bind
    (List.fold_left
       (fun result item ->
         bind result (fun types ->
             match item with
             | WS.Type (path, declaration) ->
                 let name =
                   String.concat "." (path @ [ declaration.WT.name.WT.name ])
                 in
                 if M.mem name types then Error ("Duplicate type '" ^ name ^ "'")
                 else
                   let kind =
                     match declaration.WT.definition with
                     | WT.TDRecord _ -> RecordKind
                     | WT.TDEnum _ -> SumKind
                     | WT.TDAlias _ -> AliasKind
                   in
                   Ok
                     (M.add name
                        {
                          kind;
                          params = List.map fst declaration.WT.typeParams;
                          path;
                          definition = declaration.WT.definition;
                          bounds = declaration.WT.bounds;
                          sameAs = None;
                        }
                        types)
             | _ -> Ok types))
       (Ok M.empty) items)
    validateTypes

let checkTypeDeclaration internalAccess types colliding symbols path
    (declaration : WT.typeDecl) =
  let name = String.concat "." (path @ [ declaration.WT.name.WT.name ])
  and typeParams = List.map fst declaration.WT.typeParams in
  let bounds =
    match M.find_opt name (C.traitCatalog symbols).TraitCatalog.typeBounds with
    | None -> []
    | Some (_, bounds) -> bounds
  in
  let convert reference =
    bind
      (resolveWrittenType internalAccess types path (S.of_list typeParams)
         reference)
      (fun typ ->
        map
          (fun () -> typ)
          (TraitResolution.checkType (C.traitCatalog symbols) bounds typ))
  in
  let definition =
    match declaration.WT.definition with
    | WT.TDAlias target ->
        map (fun typ -> AST.TypeAlias (name, typeParams, typ)) (convert target)
    | WT.TDRecord fields -> (
        let counts =
          List.fold_left
            (fun counts ((field : WT.recordFieldSyntax), _) ->
              let name = snd field.WT.name in
              M.add name
                (1 + Option.value (M.find_opt name counts) ~default:0)
                counts)
            M.empty fields
        in
        match
          List.find_opt
            (fun ((field : WT.recordFieldSyntax), _) ->
              M.find (snd field.WT.name) counts > 1)
            fields
        with
        | Some (field, _) ->
            Error
              ("Duplicate field '" ^ snd field.WT.name ^ "' in record type "
             ^ name)
        | None ->
            map
              (fun fields -> AST.RecordDef (name, typeParams, fields))
              (ResultList.traverse
                 (fun ((field : WT.recordFieldSyntax), _) ->
                   map
                     (fun typ -> (snd field.WT.name, typ))
                     (convert field.WT.typ))
                 fields))
    | WT.TDEnum cases ->
        map
          (fun variants -> AST.SumTypeDef (name, typeParams, variants))
          (ResultList.traverse
             (fun (_, (case : WT.enumCaseSyntax)) ->
               map
                 (fun fields ->
                   ({ AST.name = snd case.WT.name; fields } : AST.variant))
                 (ResultList.traverse
                    (fun (field : WT.enumFieldSyntax) -> convert field.WT.typ)
                    case.WT.fields))
             cases)
  in
  map
    (fun definition ->
      let id, symbols = C.internType name symbols in
      let symbols =
        match definition with
        | AST.RecordDef (_, _, fields) ->
            List.fold_left
              (fun symbols (index, (nameField, _)) ->
                snd (C.internField name nameField index symbols))
              symbols
              (List.mapi (fun index value -> (index, value)) fields)
        | AST.SumTypeDef (_, _, variants) ->
            List.fold_left
              (fun symbols (index, (variant : AST.variant)) ->
                snd
                  (C.internConstructor name variant.AST.name
                     (if S.mem variant.AST.name colliding then
                        AST.constructorRuntimeIdentity name variant.AST.name index
                          (List.length variants)
                          (List.filter_map
                             (fun (other : AST.variant) ->
                               if S.mem other.AST.name colliding then
                                 Some other.AST.name
                               else None)
                             variants)
                      else index)
                     symbols))
              symbols
              (List.mapi (fun index value -> (index, value)) variants)
        | AST.TypeAlias _ -> symbols
      in
      (C.TypeDef (id, C.checkedTypeDef definition), symbols))
    definition

(* Predeclare annotated functions before checking bodies, so calls use stable
   identities regardless of source order. The nominal registry will replace
   the restricted resolver as type declarations are brought into this path. *)
let builtinFunctions = [ "Builtin.crash" ]

(* The interpreter invokes an applicable value with the arguments at the
   call site. If a tuple-annotated callback is only called with the tuple
   components separately, check the declaration and its callers with that
   native calling convention. A packed call or an escaped callback still
   uses its declared tuple signature. *)
let[@warning "-4"] callbackParameter body name = function
  | AST.TFunction ([ AST.TTuple fields ], return)
    when WrittenLetSupport.directCallArity name body = Some (List.length fields)
    ->
      AST.TFunction (fields, return)
  | typ -> typ

let[@warning "-4"] predeclareFunctions internalAccess types items symbols =
  let builtinFunctions, builtinSymbols =
    List.fold_left
      (fun (functions, symbols) name ->
        let id, symbols = C.internFunction name symbols in
        ( M.add name
            {
              id;
              traitMethod = None;
              bounds = [];
              typeParams = [];
              allowsExplicitTypeArgs = true;
              parameters = [ AST.TString ];
              parameterNames = [];
              return = AST.TNever;
            }
            functions,
          symbols ))
      (M.empty, symbols) builtinFunctions
  in
  let intrinsicFunctions, intrinsicSymbols =
    M.fold
      (fun name (entry : AST.moduleFunc) (functions, symbols) ->
        let id, symbols = C.internFunction name symbols in
        ( M.add name
            {
              id;
              traitMethod = None;
              bounds = [];
              typeParams = entry.AST.typeParams;
              allowsExplicitTypeArgs = true;
              parameters = entry.AST.paramTypes;
              parameterNames = [];
              return = entry.AST.returnType;
            }
            functions,
          symbols ))
      (DarkStdlib.buildModuleRegistry ())
      (builtinFunctions, builtinSymbols)
  in
  (* Every signature is resolved before reporting, so a source move names all
     the fns it broke at once. *)
  let functions, symbols, errors =
    List.fold_left
      (fun (functions, symbols, errors) item ->
        let declared =
            match item with
            | WS.Function (path, fn) ->
                let name = String.concat "." (path @ [ fn.WT.name.WT.name ]) in
                if M.mem name functions then
                  Error ("Duplicate function '" ^ name ^ "'")
                else
                  let explicitParams = List.map fst fn.WT.typeParams in
                  let allParams =
                    List.fold_left
                      (fun found param ->
                        match param with
                        | WT.FPUnit _ -> found
                        | WT.FPNormal (_, _, typ, _, _, _, _) ->
                            collectWrittenTypeParams found typ)
                      explicitParams fn.WT.parameters
                    |> fun found ->
                    collectWrittenTypeParams found fn.WT.returnType
                  in
                  let typeParams = S.of_list allParams in
                  Result.map_error (fun error -> name ^ ": " ^ error)
                  @@ bind
                    (ResultList.traverse
                       (function
                         | WT.FPUnit _ -> Ok ("", AST.TUnit)
                         | WT.FPNormal (_, identifier, typ, _, _, _, _) ->
                             let name = identifier.WT.name in
                             map
                               (fun typ ->
                                 (name, callbackParameter fn.WT.body name typ))
                               (resolveWrittenType internalAccess types path
                                  typeParams typ))
                       fn.WT.parameters)
                    (fun parameters ->
                      let parameterNames, parameters = List.split parameters in
                      map
                        (fun return ->
                          let id, symbols = C.internFunction name symbols in
                          ( M.add name
                              {
                                id;
                                traitMethod = None;
                                bounds = [];
                                typeParams = allParams;
                                allowsExplicitTypeArgs =
                                  path <> [ "Builtin" ] || explicitParams <> [];
                                parameters;
                                parameterNames;
                                return;
                              }
                              functions,
                            symbols ))
                        (resolveWrittenType internalAccess types path typeParams
                           fn.WT.returnType))
            | _ -> Ok (functions, symbols)
        in
        match declared with
        | Ok (functions, symbols) -> (functions, symbols, errors)
        | Error error -> (functions, symbols, error :: errors))
      (M.empty, intrinsicSymbols, [])
      items
  in
  match errors with
  | [] -> Ok (M.fold M.add functions intrinsicFunctions, symbols)
  | _ -> Error (String.concat "\n" (List.rev errors))


let checkFunction (checkExpression : expressionChecker) globals symbols path
    (fn : WT.fnDecl) =
  let name = String.concat "." (path @ [ fn.WT.name.WT.name ]) in
  match M.find_opt name globals.functions with
  | None -> Error ("Function '" ^ name ^ "' was not predeclared")
  | Some signature -> (
      let parameterNames =
        List.mapi
          (fun index param ->
            match param with
            | WT.FPUnit _ -> "_unit" ^ string_of_int index
            | WT.FPNormal (_, identifier, _, _, _, _, _) -> identifier.WT.name)
          fn.WT.parameters
      in
      if List.length parameterNames <> List.length signature.parameters then
        Error ("Function '" ^ name ^ "' has mismatched parameter metadata")
      else
        let counts =
          List.fold_left
            (fun counts name ->
              M.add name
                (1 + Option.value (M.find_opt name counts) ~default:0)
                counts)
            M.empty parameterNames
        in
        match
          List.find_opt (fun name -> M.find name counts > 1) parameterNames
        with
        | Some duplicate -> Error ("Duplicate parameter '" ^ duplicate ^ "'")
        | None -> (
            let locals, reversed, symbols =
              List.fold_left
                (fun (locals, reversed, symbols) (name, typ) ->
                  let id, symbols = C.allocateBinding name symbols in
                  ( M.add name (typ, id) locals,
                    (id, C.checkedType typ) :: reversed,
                    symbols ))
                (M.empty, [], symbols)
                (List.combine parameterNames signature.parameters)
            in
            match NonEmptyList.tryFromList (List.rev reversed) with
            | None -> Error ("Function '" ^ name ^ "' requires a parameter")
            | Some params ->
                let returnTarget, symbols =
                  C.allocateBinding "?return" symbols
                in
                let owner = WrittenCheckingState.Function signature.id in
                let globals =
                  {
                    globals with
                    returnBoundary = Some (returnTarget, signature.return);
                    modulePath = path;
                    typeParams = S.of_list signature.typeParams;
                    bounds = signature.bounds;
                  }
                in
                let check expected =
                  checkExpression owner globals locals symbols expected
                    fn.WT.body
                in
                let[@warning "-4"] checked =
                  match check (Some signature.return) with
                  | Ok _ as result -> result
                  | Error _ as original -> (
                      match check None with
                      | Ok (actual, value, symbols)
                        when Option.is_none
                               (Unification.reconcileTypes None signature.return
                                  actual) ->
                          let state =
                            WrittenCheckingState.create owner symbols
                          in
                          let hint =
                            if signature.return = AST.TString && actual <> AST.TString
                            then ". Try wrapping it with `Stdlib.display`."
                            else ""
                          in
                          Error
                            (name ^ "'s return value expects "
                             ^ typeText signature.return ^ ", but got "
                             ^ typeText actual ^ diagnosticValue state value ^ hint)
                      | _ -> original)
                in
                map
                  (fun (bodyType, body, symbols) ->
                    ( ({
                         C.id = signature.id;
                         name;
                         typeParams = signature.typeParams;
                         params;
                         returnType = C.checkedType signature.return;
                         bodyType = C.checkedType bodyType;
                         body;
                         recursion = None;
                       }
                        : C.functionDef),
                      symbols ))
                  checked))

(* Include references to predeclared functions even when their bodies failed.
   Library selection needs those edges before forming recursive groups. *)
let dependencies program =
  let symbols = C.programSymbols program in
  let calls body =
    SpecializationIdentity.directDependencies body
    |> SpecializationIdentity.FunctionSet.elements
    |> List.filter_map (fun id -> C.functionName id symbols)
    |> S.of_list in
  List.fold_left (fun graph -> function
    | C.FunctionDef f -> M.add f.C.name (calls f.C.body) graph
    | C.ValueDef v -> M.add v.C.name (calls v.C.body) graph
    | C.TypeDef _ | C.Expression _ -> graph)
    M.empty (C.programTopLevels program)

let[@warning "-4"] attachRecursiveGroups graph program =
  let symbols = C.programSymbols program
  and topLevels = C.programTopLevels program in
  let functions =
    List.filter_map
      (function C.FunctionDef func -> Some func | _ -> None)
      topLevels
  in
  let required key inventory =
    match M.find_opt key inventory with
    | Some value -> value
    | None -> Crash.crash ("Missing recursive function '" ^ key ^ "'")
  in
  (* Mutual reachability defines an SCC, but materializing every root's closure
    and partitioning the entire remaining catalog for each function is quadratic.
    Classify once, then restore source order for both groups and their members:
    graph traversal order must never change semantic identities. *)
  let indices =
    M.of_list
      (List.mapi
         (fun index (func : C.functionDef) -> (func.C.name, index))
         functions)
  in
  let edges =
    Array.of_list
      (List.map
         (fun (func : C.functionDef) ->
           S.elements (required func.C.name graph)
           |> List.filter_map (fun name -> M.find_opt name indices))
         functions)
  in
  let components = StronglyConnectedComponents.classify edges in
  let members = Array.make (Array.length components) [] in
  List.iteri
    (fun index func ->
      let component = components.(index) in
      members.(component) <- func :: members.(component))
    functions;
  let emitted = Array.make (Array.length components) false in
  let orderedGroups =
    List.mapi (fun index _ -> components.(index)) functions
    |> List.filter_map (fun component ->
        if emitted.(component) then None
        else (
          emitted.(component) <- true;
          Some (List.rev members.(component))))
  in
  let sourceOrdinals =
    M.of_list
      (List.filter_map
         (function
           | index, C.FunctionDef definition ->
               Some (definition.C.name, index + 1)
           | _ -> None)
         (List.mapi (fun index value -> (index, value)) topLevels))
  in
  let rec groups ordinal remaining resolved =
    match remaining with
    | [] -> resolved
    | [] :: _ -> Crash.crash "Recursive component has no members"
    | ((first : C.functionDef) :: sameGroup) :: later ->
        let availability =
          if sameGroup <> [] then AST.MutualRecursiveMember
          else if S.mem first.C.name (required first.C.name graph) then
            AST.SelfRecursiveMember
          else AST.CompletedGroupMember
        in
        let resolved =
          List.fold_left
            (fun resolved (groupIndex, (definition : C.functionDef)) ->
              let sourceOrdinal = required definition.C.name sourceOrdinals in
              let parsed : AST.parsedRecursiveMember =
                {
                  AST.binding =
                    AST.namedBindingId sourceOrdinal definition.C.name;
                  boundary = AST.scopeBoundaryId 0;
                  member = AST.recursiveMemberId sourceOrdinal;
                  sourceName = definition.C.name;
                  kind = AST.TopLevelFunctionMember;
                }
              in
              let resolvedMember : AST.resolvedRecursiveMember =
                {
                  AST.parsed;
                  group = AST.topLevelRecursiveGroupId ordinal;
                  groupIndex;
                  availability;
                }
              in
              let functionType =
                AST.TFunction
                  ( List.map snd
                      (NonEmptyList.toList
                         (C.functionParameterTypes definition)),
                    C.functionReturnType definition )
              in
              let checkedMember : C.recursiveMember =
                {
                  C.resolved = resolvedMember;
                  monomorphicType = C.checkedType functionType;
                }
              in
              M.add definition.C.name checkedMember resolved)
            resolved
            (List.mapi (fun index value -> (index, value)) (first :: sameGroup))
        in
        groups (ordinal + 1) later resolved
  in
  let resolved = groups 0 orderedGroups M.empty in
  C.programFromCheckedParts
    ( symbols,
      List.map
        (function
          | C.FunctionDef definition ->
              C.FunctionDef
                {
                  definition with
                  C.recursion = M.find_opt definition.C.name resolved;
                }
          | other -> other)
        topLevels )

(* Only library imports may be unavailable. A failed value can still be
   a forward reference until the other initializers have settled. *)
let partitionFailures optional failures =
  let collect (errors, missing) (item, error) =
    let name =
      match item with
      | WS.Function (path, fn) -> Some (String.concat "." (path @ [ fn.WT.name.WT.name ]))
      | WS.Value (path, value) -> Some (String.concat "." (path @ [ value.WT.name.WT.name ]))
      | WS.Type _ | WS.Trait _ | WS.Impl _ | WS.Expression _ -> None
    in
    match name with
    | Some name when S.mem name optional -> (errors, M.add name error missing)
    | _ -> (error :: errors, missing)
  in
  match List.fold_left collect ([], M.empty) failures with
  | [], missing -> Ok missing
  | errors, _ -> Error (String.concat "\n" errors)

let checkBatch checkItem state items =
  List.fold_left
    (fun (state, failed) item ->
      match checkItem state item with
      | Ok state -> (state, failed)
      | Error error -> (state, (item, error) :: failed))
    (state, []) items

let rec settleValues checkItem state pending =
  let state, failed = checkBatch checkItem state pending in
  match failed with
  | [] -> (state, [])
  | _ when List.length failed = List.length pending -> (state, failed)
  | _ -> settleValues checkItem state (List.rev_map fst failed)

(* Follow checked tail calls so a raising wrapper can precede its callee in
   an imported batch. A return scope can still produce a value via `?`. *)
let[@warning "-4"] closeNonReturningFunctions globals definitions =
  let module F = SpecializationIdentity.FunctionSet in
  let rec tailCallee = function
    | C.Call (id, _) | C.TypeApp (id, _, _) -> Some id
    | C.Let (_, _, body) | C.Sequence (_, body) -> tailCallee body
    | _ -> None
  in
  let callers =
    List.fold_left
      (fun callers -> function
        | C.FunctionDef definition -> (
            match tailCallee definition.C.body with
            | Some callee ->
                FunctionIdMap.change callee
                  (fun known ->
                    Some (definition.C.id :: Option.value ~default:[] known))
                  callers
            | None -> callers)
        | _ -> callers)
      FunctionIdMap.empty definitions
  in
  let rec visit known = function
    | [] -> known
    | id :: pending when F.mem id known -> visit known pending
    | id :: pending ->
        let direct = Option.value ~default:[] (FunctionIdMap.tryFind id callers) in
        visit (F.add id known) (List.rev_append direct pending)
  in
  let seeds =
    FunctionIdMap.fold
      (fun pending callee direct ->
        if F.mem callee globals.nonReturningFunctions then
          List.rev_append direct pending
        else pending)
      [] callers
  in
  {
    globals with
    nonReturningFunctions = visit globals.nonReturningFunctions seeds;
  }

let checkItems ~optional ?(useNonReturningBody = fun _ -> true)
    ?(savedMethods = []) ?(savedBounds = [])
    (checkExpression : expressionChecker) baseEnvironment allowInternal
    requireEntry items =
  bind (predeclareTypes items) (fun localTypes ->
      let baseGlobals, baseSymbols =
        match baseEnvironment with
        | Some (Environment (globals, symbols)) -> (globals, symbols)
        | None -> (emptyGlobals, C.emptySymbols ())
      in
      let internalAccess =
        {
          compilerSource = allowInternal;
          darkDeclared =
            (if allowInternal then baseGlobals.internalAccess.darkDeclared
             else
               S.union baseGlobals.internalAccess.darkDeclared
                 (localDarkInternals baseGlobals items));
        }
      in
      let[@warning "-4"] baseImplemented =
        List.fold_left
          (fun found (implementation : traitImplementation) ->
            match implementation.selfType with
            | AST.TRecord (name, _) | AST.TSum (name, _) -> S.add name found
            | _ -> found)
          S.empty baseGlobals.implementations
      in
      let localTypes, items =
        (* Only local declarations become aliases. *)
        if M.is_empty localTypes then (localTypes, items)
        else
          TypeIdentity.unify internalAccess baseGlobals.types baseImplemented
            localTypes items
      in
      let types = M.fold M.add localTypes baseGlobals.types in
      let items, implementations =
        WrittenTraitSupport.materialize
          (List.length baseGlobals.implementations)
          items
      in
      bind
        (WrittenTraitSupport.predeclare internalAccess types baseGlobals items
           baseSymbols) (fun (baseGlobals, baseSymbols) ->
          bind (predeclareFunctions internalAccess types items baseSymbols)
            (fun (localFunctions, symbols) ->
              let functions =
                M.fold M.add localFunctions baseGlobals.functions
              in
              (* Hidden library cases still determined the layout of shared code. *)
              let colliding =
                S.union baseGlobals.collidingCases (collidingCaseNames types)
              in
              let nonReturningFunctions =
                (* A source unit can replace an earlier declaration with the
                   same identity. Check the new body before applying its facts. *)
                M.fold
                  (fun _ signature known ->
                    SpecializationIdentity.FunctionSet.remove signature.id known)
                  localFunctions baseGlobals.nonReturningFunctions
              in
              let initialGlobals =
                {
                  baseGlobals with
                  functions;
                  nonReturningFunctions;
                  types;
                  collidingCases = colliding;
                  internalAccess;
                  modulePath = [];
                  typeParams = S.empty;
                  itemNames =
                    List.fold_left
                      (fun names item ->
                        match item with
                        | WS.Function (_, fn) -> S.add fn.WT.name.WT.name names
                        | WS.Value (_, value) ->
                            S.add value.WT.name.WT.name names
                        | WS.Type _ | WS.Trait _ | WS.Impl _ | WS.Expression _ ->
                            names)
                      baseGlobals.itemNames items;
                }
              in
              bind (WrittenTraitSupport.prepareBounds initialGlobals items)
                (fun initialGlobals ->
                  bind
                    (WrittenTraitSupport.validate initialGlobals implementations)
                    (fun initialGlobals ->
                      let initialGlobals =
                        {
                          initialGlobals with
                          functions =
                            WrittenTraitSupport.functions initialGlobals;
                        }
                      in
                      bind
                        (bind (WrittenTraitSupport.catalog initialGlobals symbols)
                           (fun catalog ->
                             bind
                               (WrittenTraitSupport.installSavedMethods
                                  initialGlobals catalog symbols savedMethods)
                               (fun (globals, symbols) ->
                                 map
                                   (fun symbols -> (globals, symbols))
                                   (WrittenTraitSupport.installSavedBounds
                                      globals symbols savedBounds))))
                        (fun (initialGlobals, symbols) ->
                          let checkItem (globals, symbols, reversed, entryType)
                              item =
                            let itemName =
                              match item with
                              | WS.Function (path, fn) ->
                                  String.concat "."
                                    (path @ [ fn.WT.name.WT.name ])
                              | WS.Value (path, value) ->
                                  String.concat "."
                                    (path @ [ value.WT.name.WT.name ])
                              | WS.Type (path, declaration) ->
                                  String.concat "."
                                    (path @ [ declaration.WT.name.WT.name ])
                              | WS.Trait (path, declaration) ->
                                  String.concat "."
                                    (path @ [ declaration.WT.name.WT.name ])
                              | WS.Impl (path, declaration) ->
                                  String.concat "."
                                    (path
                                    @ [
                                        "impl";
                                        WS.qualifiedType declaration.WT.trait_;
                                      ])
                              | WS.Expression (path, _) ->
                                  String.concat "." (path @ [ "<entry>" ])
                            in
                            let checked =
                              match item with
                              | WS.Function (path, fn) ->
                                  map
                                    (fun ((definition : C.functionDef), symbols) ->
                                      let[@warning "-4"] globals =
                                        match definition.C.body with
                                        | C.ReturnScope _ -> globals
                                        | _
                                          when useNonReturningBody definition.C.name
                                               && C.semanticType definition.C.bodyType = AST.TNever ->
                                            {
                                              globals with
                                              nonReturningFunctions =
                                                SpecializationIdentity.FunctionSet.add
                                                  definition.C.id
                                                  globals.nonReturningFunctions;
                                            }
                                        | _ -> globals
                                      in
                                      ( globals,
                                        symbols,
                                        C.FunctionDef definition :: reversed,
                                        entryType ))
                                    (checkFunction checkExpression globals
                                       symbols path fn)
                              | WS.Value (path, value) -> (
                                  let name =
                                    String.concat "."
                                      (path @ [ value.WT.name.WT.name ])
                                  in
                                  let[@warning "-4"] genericAlias =
                                    let source =
                                      match value.WT.body with
                                      | WT.EVariable (_, name) -> Some [ name ]
                                      | WT.EFnName (_, name) ->
                                          Some (qualifiedFnName name)
                                      | _ -> None
                                    in
                                    Option.bind source (fun source ->
                                        match
                                          resolveFunction
                                            { globals with modulePath = path }
                                            source
                                        with
                                        | Some signature
                                          when signature.typeParams <> [] ->
                                            Some signature
                                        | _ -> None)
                                  in
                                  match genericAlias with
                                  | Some signature ->
                                      (* A pure polymorphic function alias has no single runtime
                                 closure. Resolve each use to the same function identity
                                 and specialize it there, preserving alias equality. *)
                                      Ok
                                        ( {
                                            globals with
                                            functions =
                                              M.add name signature
                                                globals.functions;
                                          },
                                          symbols,
                                          reversed,
                                          entryType )
                                  | None ->
                                      let declared =
                                        match value.WT.typ with
                                        | None -> Ok None
                                        | Some typ ->
                                            map Option.some
                                              (resolveWrittenType internalAccess
                                                 types path S.empty typ)
                                      in
                                      bind declared (fun declared ->
                                      map
                                        (fun (typ, body, symbols) ->
                                          let typ =
                                            Option.value declared ~default:typ
                                          in
                                          let id, symbols =
                                            C.internValue name symbols
                                          in
                                          let definition : C.valueDef =
                                            {
                                              C.id;
                                              name;
                                              typ = C.checkedType typ;
                                              body;
                                            }
                                          in
                                          ( {
                                              globals with
                                              values =
                                                M.add name (typ, id)
                                                  globals.values;
                                            },
                                            symbols,
                                            C.ValueDef definition :: reversed,
                                            entryType ))
                                        (checkExpression (WrittenCheckingState.Value name)
                                           { globals with modulePath = path }
                                           M.empty symbols declared
                                           value.WT.body)))
                              | WS.Expression (path, expr) -> (
                                  match entryType with
                                  | Some _ ->
                                      Error "Multiple program entry expressions"
                                  | None ->
                                      let globals =
                                        closeNonReturningFunctions globals reversed
                                      in
                                      map
                                        (fun (typ, body, symbols) ->
                                          ( globals,
                                            symbols,
                                            C.Expression body :: reversed,
                                            Some typ ))
                                        (checkExpression WrittenCheckingState.Entry
                                           { globals with modulePath = path }
                                           M.empty symbols None expr))
                              | WS.Trait _ | WS.Impl _ ->
                                  Ok (globals, symbols, reversed, entryType)
                              | WS.Type (path, declaration) ->
                                  map
                                    (fun (definition, symbols) ->
                                      ( globals,
                                        symbols,
                                        definition :: reversed,
                                        entryType ))
                                    (checkTypeDeclaration globals.internalAccess
                                       globals.types globals.collidingCases
                                       symbols path declaration)
                            in
                            Result.map_error
                              (fun error -> itemName ^ ": " ^ error)
                              checked
                          in
                          let values, rest =
                            List.partition
                              (function
                                | WS.Value _ -> true
                                | WS.Function _ | WS.Type _ | WS.Trait _
                                | WS.Impl _ | WS.Expression _ ->
                                    false)
                              items
                          in
                          let state, failedValues =
                            settleValues checkItem (initialGlobals, symbols, [], None) values
                          in
                          let (finalGlobals, finalSymbols, reversed, entryType), failed =
                            checkBatch checkItem state rest
                          in
                          bind (partitionFailures optional (failed @ failedValues))
                            (fun missing ->
                              match (requireEntry, entryType) with
                              | true, None ->
                                  Error "Program requires an entry expression"
                              | _, typ ->
                                  let finalGlobals =
                                    closeNonReturningFunctions finalGlobals reversed
                                  in
                                  Ok
                                    ( Option.value typ ~default:AST.TUnit,
                                      C.programFromCheckedParts (finalSymbols, List.rev reversed),
                                      Environment (finalGlobals, finalSymbols), missing
                                    ))))))))
