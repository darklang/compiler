(* Shared type inventories and structural-record checking from WrittenTypeSupport.ml. *)
module WT = WrittenTypes
module M = StringOrder.Map
module S = StringOrder.Set

let bind = Result.bind
let map = Result.map

type locals = (AST.semanticType * AST.bindingId) M.t

type checkedExpression =
  AST.semanticType * CheckedAST.expr * WrittenCheckingState.t

type functionSignature = {
  id : AST.functionId;
  traitMethod : (string * string) option;
  bounds : TraitCatalog.obligation list;
  typeParams : string list;
  allowsExplicitTypeArgs : bool;
  parameters : AST.semanticType list;
  (* [] where the declaration names none, as for builtins *)
  parameterNames : string list;
  parameterAnnotations : (string list * WT.typeReference option list) option;
  return : AST.semanticType;
}

type typeKind = RecordKind | SumKind | AliasKind

type typeEntry = {
  kind : typeKind;
  params : string list;
  path : string list;
  definition : WT.typeDefinition;
  bounds : WT.typeParamBound list;
  sameAs : string option;
}

type typeInventory = typeEntry M.t

(* Traits occupy their own identity catalog, never the nominal type inventory. *)
type traitSignature = {
  identity : string;
  methodOrder : string list;
  traitParams : string list;
  requirements : TraitCatalog.obligation list;
  methods : functionSignature M.t;
}

type traitImplementation = {
  identity : string;
  packageLocation : string;
  traitName : string;
  selfType : AST.semanticType;
  typeParams : string list;
  bounds : TraitCatalog.obligation list;
  methodArguments : (AST.semanticType list * string list) M.t;
  traitArgs : AST.semanticType list;
  methodFunctions : functionSignature M.t;
}

(* Which `__` names a source may reference. darkc's own sources see every one;
   user and package code sees only those dark itself declares (imported
   interpreter sources, package-server units, its own declarations), so
   compiler helpers (raw memory, RawPtr, support modules) stay unreachable. *)
type internalAccess = { compilerSource : bool; darkDeclared : S.t }

let compilerAccess = { compilerSource = true; darkDeclared = S.empty }

type globals = {
  traits : traitSignature M.t;
  implementations : traitImplementation list;
  functions : functionSignature M.t;
  nonReturningFunctions : SpecializationIdentity.FunctionSet.t;
  unavailableDeclarations : string M.t;
  values : locals;
  types : typeInventory;
  collidingCases : S.t;
  internalAccess : internalAccess;
  typeParams : S.t;
  modulePath : string list;
  bounds : TraitCatalog.obligation list;
  returnBoundary : (AST.bindingId * AST.semanticType) option;
  (* the fn, parameter index and name a lambda being checked is passed as *)
  lambdaParameter : (string * int * string) option;
  (* the names the body being checked reads where nothing binds them; a
     speculative check of a part, missing the part's own bindings, can't tell *)
  freeNames : StringOrder.Set.t;
  (* the fns and values the source declares, by last name: one checked before
     its declaration is a forward reference, not an unbound name *)
  itemNames : StringOrder.Set.t;
}

let emptyGlobals =
  {
    traits = M.empty;
    implementations = [];
    functions = M.empty;
    nonReturningFunctions = SpecializationIdentity.FunctionSet.empty;
    unavailableDeclarations = M.empty;
    values = M.empty;
    types = M.empty;
    collidingCases = S.empty;
    internalAccess = { compilerSource = false; darkDeclared = S.empty };
    typeParams = S.empty;
    modulePath = [];
    bounds = [];
    returnBoundary = None;
    lambdaParameter = None;
    freeNames = StringOrder.Set.empty;
    itemNames = StringOrder.Set.empty;
  }

let[@warning "-4"] collidingCaseNames types =
  let byName =
    M.fold
      (fun owner entry grouped ->
        match entry.definition with
        | WT.TDEnum cases ->
            List.fold_left
              (fun grouped (_, (item : WT.enumCaseSyntax)) ->
                let name = snd item.WT.name in
                M.add name
                  (owner :: Option.value (M.find_opt name grouped) ~default:[])
                  grouped)
              grouped cases
        | _ -> grouped)
      types M.empty
  in
  M.fold
    (fun name owners result ->
      if S.cardinal (S.of_list owners) > 1 then S.add name result else result)
    byName S.empty

let caseTag colliding (types : typeInventory) owner caseName ordinal =
  if S.mem caseName colliding then
    let names =
      match M.find_opt owner types with
      | Some { definition = WT.TDEnum cases; _ } ->
          List.map
            (fun (_, (case : WT.enumCaseSyntax)) -> snd case.WT.name)
            cases
      | Some { definition = WT.TDAlias _ | WT.TDRecord _; _ } | None ->
          [ caseName ]
    in
    AST.constructorRuntimeIdentity owner caseName ordinal (List.length names)
      (List.filter (fun name -> S.mem name colliding) names)
  else ordinal

let qualifiedFnName (name : WT.qualifiedFnIdentifier) =
  List.map
    (fun ((identifier : WT.identifier), _) -> identifier.WT.name)
    name.WT.modules
  @ [ name.WT.fn.WT.name ]

let hiddenBuiltin access (name : WT.qualifiedFnIdentifier) =
  (not access.compilerSource)
  && name.WT.origin = WT.Explicit
  &&
  match name.WT.modules with
  | [ ({ WT.name = "Builtin"; _ }, _) ] -> true
  | _ -> false

(* [spelling] is the name as written; [resolved] the declaration it names, if
   any. An unresolved `__` spelling reports as internal, as before. *)
let hiddenInternal access spelling resolved =
  (not access.compilerSource)
  && List.exists (String.starts_with ~prefix:"__") spelling
  && not
       (Option.fold ~none:false
          ~some:(fun name -> S.mem name access.darkDeclared)
          resolved)

let constructorCandidates globals caseName =
  let candidates =
    List.filter
      (fun (canonical, entry) ->
        (not
           (hiddenInternal globals.internalAccess
              (String.split_on_char '.' canonical)
              (Some canonical)))
        &&
        match entry.definition with
        | WT.TDEnum cases ->
            List.exists
              (fun (_, (variant : WT.enumCaseSyntax)) ->
                snd variant.WT.name = caseName)
              cases
        | WT.TDAlias _ | WT.TDRecord _ -> false)
      (M.bindings globals.types)
  in
  let rec nearestScope path =
    match List.filter (fun (_, entry) -> entry.path = path) candidates with
    | [] -> (
        match List.rev path with
        | [] -> candidates
        | _ :: parent -> nearestScope (List.rev parent))
    | scoped -> scoped
  in
  nearestScope globals.modulePath

let internalNameError spelling =
  "Internal identifier not allowed in user code: " ^ String.concat "." spelling

let functionName globals segments =
  let spelling = String.concat "." segments in
  let candidates =
    NameResolution.candidateSpellings NameResolution.Callable globals.modulePath
      spelling
  in
  let fallback =
    match segments with
    | traitName :: _ when M.mem ("Darklang.Stdlib." ^ traitName) globals.traits
      ->
        [ "Darklang.Stdlib." ^ spelling ]
    | _ -> []
  in
  List.find_opt
    (fun candidate -> M.mem candidate globals.functions)
    (candidates @ fallback)

let resolveFunction globals segments =
  Option.bind (functionName globals segments) (fun name ->
      M.find_opt name globals.functions)

let valueName globals segments =
  List.find_opt
    (fun candidate -> M.mem candidate globals.values)
    (NameResolution.candidateSpellings NameResolution.Value globals.modulePath
       (String.concat "." segments))

let resolveValue globals segments =
  Option.bind (valueName globals segments) (fun name ->
      M.find_opt name globals.values)

let unavailableDeclaration globals segments =
  if M.is_empty globals.unavailableDeclarations then None
  else
    let spelling = String.concat "." segments in
    let find kind =
      NameResolution.candidateSpellings kind globals.modulePath spelling
      |> List.find_map (fun name ->
          if hiddenInternal globals.internalAccess segments (Some name) then None
          else M.find_opt name globals.unavailableDeclarations)
    in
    match find NameResolution.Callable with
    | Some _ as diagnostic -> diagnostic
    | None -> find NameResolution.Value

let typeText = CheckingDiagnostics.diagnosticTypeText

let mismatchText wanted actual =
  "Expected " ^ typeText wanted ^ ", got " ^ typeText actual

let requireType expected actual =
  match expected with
  | Some typ when Option.is_none (Unification.reconcileTypes None typ actual) ->
      Error (mismatchText typ actual)
  | _ -> Ok ()

let quoteDiagnosticLiteral ?preview quote value =
  let rendered = Buffer.create (String.length value + 2) in
  let rec append offset width prefixEnd =
    if offset < String.length value then
      let length = Uchar.utf_decode_length (String.get_utf_8_uchar value offset) in
      let piece =
        match value.[offset] with
        | '\\' -> "\\\\"
        | '\n' -> "\\n"
        | '\r' -> "\\r"
        | '\t' -> "\\t"
        | c when c = quote -> "\\" ^ String.make 1 c
        | _ -> String.sub value offset length
      in
      let next = width + if length > 1 then 1 else String.length piece in
      let prefixEnd =
        match preview with
        | Some (prefixWidth, _) when width <= prefixWidth && next > prefixWidth
          ->
            Some (Buffer.length rendered)
        | _ -> prefixEnd
      in
      match (preview, prefixEnd) with
      | Some (_, maxWidth), Some cutoff when next > maxWidth ->
          Buffer.truncate rendered cutoff;
          Buffer.add_string rendered "..."
      | _ ->
          Buffer.add_string rendered piece;
          append (offset + length) next prefixEnd
  in
  Buffer.add_char rendered quote;
  append 0 0 None;
  Buffer.add_char rendered quote;
  Buffer.contents rendered

(* A pending integer can take a width from the opposite operand, even inside
   a compound value. A failed constraint leaves the literal at its default
   width for the subsequent compatibility check. *)
let constrainEqualityIntegers left right symbols =
  if
    WrittenCheckingState.hasPendingIntegerInType symbols left
    || WrittenCheckingState.hasPendingIntegerInType symbols right
  then
    match WrittenCheckingState.constrain left right symbols with
    | Ok symbols -> symbols
    | Error _ -> WrittenCheckingState.defaultRelatedIntegers [ left; right ] symbols
  else symbols

(* Values used in diagnostics come from checked literals. Expressions that
   need evaluation may supply a value only on an existing runtime error path. *)
let[@warning "-4"] diagnosticLiteral state expression =
  let module C = CheckedAST in
  let symbols = WrittenCheckingState.symbols state in
  let nominal typ name args =
    typeText
      (typ
         ( name,
           List.map
             (fun arg ->
               WrittenCheckingState.resolve state (C.semanticType arg))
             args ))
  in
  let join left right values =
    Some (left ^ String.concat ", " values ^ right)
  in
  let gather render values =
    let rec loop reversed = function
      | [] -> Some (List.rev reversed)
      | value :: rest ->
          Option.bind (render value) (fun text -> loop (text :: reversed) rest)
    in
    loop [] values
  in
  let rec render showEmptyListType = function
    | C.UnitLiteral -> Some "()"
    | C.PendingIntegerLiteral (value, _) | C.Int64Literal value ->
        Some (Int64.to_string value)
    | C.Int32Literal value -> Some (Int32.to_string value ^ "s32")
    | C.BigIntLiteral value -> Some (Z.to_string value)
    | C.BoolLiteral value -> Some (string_of_bool value)
    | C.StringLiteral value -> Some (quoteDiagnosticLiteral '"' value)
    | C.CharLiteral value -> Some (quoteDiagnosticLiteral '\'' value)
    | C.FloatLiteral value ->
        Some
          (if Float.is_finite value then FloatFormat.structural value
           else FloatFormat.roundTrip value)
    | C.ListLiteral [] when showEmptyListType -> Some "List<_> []"
    | C.ListLiteral values -> collection showEmptyListType "[" "]" values
    | C.TupleLiteral values ->
        collection showEmptyListType "(" ")" (C.tupleElementsToList values)
    | C.Lambda _ -> Some "(lambda)"
    | C.Constructor (reference, values) ->
        let case = AST.constructorIdValue reference.C.constructorId in
        Option.bind (C.typeName reference.C.typeId symbols) (fun owner ->
            let builtin =
              owner = "Darklang.Stdlib.Option.Option"
              || owner = "Darklang.Stdlib.Result.Result"
            in
            let name =
              if builtin then case
              else
                nominal
                  (fun (name, args) -> AST.TSum (name, args))
                  owner reference.C.typeArgs
                ^ "." ^ case
            in
            match values with
            | [] -> Some name
            | _ ->
                collection
                  (showEmptyListType || not builtin)
                  (name ^ "(") ")" values)
    | C.RecordLiteral (reference, fields) ->
        let field (id, value) =
          Option.bind (C.fieldInfo id symbols) (fun (_, name) ->
              Option.map (fun value -> (name, value)) (render true value))
        in
        Option.bind (C.typeName reference.C.typeId symbols) (fun owner ->
            let fields =
              C.recordFieldsInSourceOrder fields
              |> List.sort (fun (left, _) (right, _) ->
                  Int.compare
                    (AST.fieldRuntimeIndex left)
                    (AST.fieldRuntimeIndex right))
            in
            Option.bind (gather field fields) (fun fields ->
                let name =
                  nominal
                    (fun (name, args) -> AST.TRecord (name, args))
                    owner reference.C.typeArgs
                in
                join (name ^ " { ") " }"
                  (List.map (fun (key, value) -> key ^ ": " ^ value) fields)))
    | C.DictLiteral (_, _, []) -> Some "{}"
    | C.DictLiteral (_, _, entries) ->
        let entry (key, value) =
          let key =
            match key with
            | C.TypeApp (id, _, args)
              when C.functionName id symbols = Some "__dict_check_key" ->
                NonEmptyList.head args
            | _ -> key
          in
          match key with
          | C.StringLiteral key ->
              Option.map
                (fun value -> (key, value))
                (render showEmptyListType value)
          | _ -> None
        in
        Option.bind (gather entry entries) (fun entries ->
            let entries =
              List.fold_left
                (fun map (key, value) -> M.add key value map)
                M.empty entries
            in
            join "{ " " }"
              (List.map
                 (fun (key, value) ->
                   quoteDiagnosticLiteral '"' key ^ ": " ^ value)
                 (M.bindings entries)))
    | _ -> None
  and collection showEmptyListType left right values =
    Option.bind (gather (render showEmptyListType) values) (join left right)
  in
  render false expression

let diagnosticValue symbols value =
  Option.fold ~none:""
    ~some:(fun text -> " (" ^ text ^ ")")
    (diagnosticLiteral symbols value)

(* Only replace a contextual error when the same expression checks on its own
   and its inferred type really is incompatible with the expected type. *)
let incompatibleExpression check symbols wanted expression =
  match check symbols None expression with
  | Ok (actual, value, symbols) ->
      let symbols =
        WrittenCheckingState.defaultRelatedIntegers [ wanted; actual ] symbols
      in
      let actual = WrittenCheckingState.resolve symbols actual in
      let wanted = WrittenCheckingState.resolve symbols wanted in
      if Option.is_none (Unification.reconcileTypes None wanted actual) then
        Some (wanted, actual, value, symbols)
      else None
  | Error _ -> None

let explainMismatch ?(renderValue = diagnosticValue) check symbols expected expression result describe =
  match (result, expected) with
  | (Error _ as original), Some wanted -> (
      match incompatibleExpression check symbols wanted expression with
      | Some (wanted, actual, value, symbols) ->
          Error (describe wanted actual (renderValue symbols value))
      | None -> original)
  | Ok _, _ | Error _, None -> result

(* A whole conditional may have no type if its result branches disagree. On
   a failed return check, identify the conflicting branch in source order.
   This replay only supplies a diagnostic. The original check stays in force. *)
let[@warning "-4"] conditionalReturnMismatch check symbols wanted expression
    describe =
  let rec search symbols wanted expression =
    match expression with
    | WT.EIf (_, condition, yes, Some no, _, _, _) -> (
        match check symbols (Some AST.TBool) condition with
        | Ok (AST.TBool, _, symbols) -> (
            match check symbols (Some wanted) yes with
            | Error _ -> search symbols wanted yes
            | Ok (yesType, _, symbols) ->
                let branchType =
                  if yesType = AST.TNever then wanted else yesType
                in
                let symbols =
                  WrittenCheckingState.defaultRelatedIntegers [ branchType ]
                    symbols
                in
                let wanted = WrittenCheckingState.resolve symbols branchType in
                search symbols wanted no)
        | Ok _ | Error _ -> None)
    | _ -> (
        match check symbols (Some wanted) expression with
        | Ok _ -> None
        | Error _ ->
            Option.map
              (fun (wanted, actual, value, symbols) ->
                describe wanted actual (diagnosticValue symbols value))
              (incompatibleExpression check symbols wanted expression))
  in
  match expression with
  | WT.EIf _ -> search symbols wanted expression
  | _ -> None

(* Evaluate the prefix of an eager expression in source order. The suffix
   cannot execute once an operand has failed. *)
let[@warning "-4"] firstAbortingOperand operands =
  let rec find preceding = function
    | [] -> None
    | (AST.TNever, abort) :: _ ->
        Some
          (List.fold_left
             (fun next prior -> CheckedAST.Sequence (prior, next))
             abort preceding)
    | (_, CheckedAST.ListLiteral []) :: rest -> find preceding rest
    | (_, expression) :: rest -> find (expression :: preceding) rest
  in
  find [] operands

let bareIntegerType = WrittenIntegerLiteral.contextualType

let isBare (suffix : Tokenizer.tokenRange) =
  suffix.Tokenizer.start = suffix.Tokenizer.end_

let checkedLiteral expected symbols typ expression =
  let typ = WrittenCheckingState.resolve symbols typ in
  let expected = Option.map (WrittenCheckingState.resolve symbols) expected in
  Result.bind (requireType expected typ) (fun () ->
      let constrained =
        match expected with
        | None -> Ok symbols
        | Some wanted -> WrittenCheckingState.constrain wanted typ symbols
      in
      Result.map
        (fun symbols ->
          let typ = WrittenCheckingState.resolve symbols typ in
          let resolved =
            (* A declared type parameter keeps its identity until specialization,
               even when the expected type supplies a concrete hint. *)
            if typ = AST.TNever
               || List.exists
                    (fun name ->
                      not (WrittenCheckingState.isFlexible symbols (AST.TVar name)))
                    (Types.collectTypeVarsInType typ [])
            then typ
            else
              Option.value
                (Option.bind expected (fun wanted ->
                     Unification.reconcileTypes None
                       (WrittenCheckingState.resolve symbols wanted)
                       typ))
                ~default:typ
          in
          (resolved, expression, symbols))
        constrained)

(* Resolve the type syntax while retaining the compiler's nominal registry as
   the authority for custom names. No source AST type is constructed here. *)
let rec typeReference resolveCustom typeParams reference =
  let convert = typeReference resolveCustom typeParams in
  let convertMany references = ResultList.traverse convert references in
  match reference with
  | WT.TUnit _ -> Ok AST.TUnit
  | WT.TBool _ -> Ok AST.TBool
  | WT.TInt _ -> Ok AST.TInt
  | WT.TInt8 _ -> Ok AST.TInt8
  | WT.TUInt8 _ -> Ok AST.TUInt8
  | WT.TInt16 _ -> Ok AST.TInt16
  | WT.TUInt16 _ -> Ok AST.TUInt16
  | WT.TInt32 _ -> Ok AST.TInt32
  | WT.TUInt32 _ -> Ok AST.TUInt32
  | WT.TInt64 _ -> Ok AST.TInt64
  | WT.TUInt64 _ -> Ok AST.TUInt64
  | WT.TInt128 _ -> Ok AST.TInt128
  | WT.TUInt128 _ -> Ok AST.TUInt128
  | WT.TFloat _ -> Ok AST.TFloat64
  | WT.TChar _ -> Ok AST.TChar
  | WT.TString _ -> Ok AST.TString
  | WT.TDateTime _ -> Ok AST.TDateTime
  | WT.TUuid _ -> resolveCustom [] "Uuid" []
  | WT.TBlob _ -> Ok AST.TBlob
  | WT.TList (_, _, _, inner, _) ->
      map (fun typ -> AST.TList typ) (convert inner)
  | WT.TDict (_, _, _, key, _, value, _) ->
      bind (convert key) (fun key ->
          map (fun value -> AST.TDict (key, value)) (convert value))
  | WT.TTuple (_, first, _, second, rest, _, _) ->
      map
        (fun types -> AST.TTuple types)
        (convertMany (first :: second :: List.map snd rest))
  | WT.TFn (_, arguments, ret) ->
      bind
        (convertMany (List.map fst arguments))
        (fun arguments ->
          map (fun ret -> AST.TFunction (arguments, ret)) (convert ret))
  | WT.TVariable (_, _, (_, name)) ->
      if S.mem name typeParams then Ok (AST.TVar name)
      else Error ("Undeclared type parameter '" ^ name ^ "'")
  | WT.TCustom name ->
      bind (convertMany name.WT.typeArgs) (fun args ->
          resolveCustom
            (List.map
               (fun ((identifier : WT.identifier), _) -> identifier.WT.name)
               name.WT.modules)
            name.WT.typ.WT.name args)

(* Function annotations may introduce type parameters without listing them
   after the function name. Keep their first-seen order for positional calls. *)
let rec collectWrittenTypeParams found reference =
  let collect = collectWrittenTypeParams in
  let collectMany items = List.fold_left collect found items in
  match reference with
  | WT.TVariable (_, _, (_, name)) ->
      if List.mem name found then found else found @ [ name ]
  | WT.TList (_, _, _, inner, _) -> collect found inner
  | WT.TDict (_, _, _, key, _, value, _) -> collect (collect found key) value
  | WT.TTuple (_, first, _, second, rest, _, _) ->
      collectMany (first :: second :: List.map snd rest)
  | WT.TFn (_, arguments, ret) ->
      collect (collectMany (List.map fst arguments)) ret
  | WT.TCustom name -> collectMany name.WT.typeArgs
  | WT.TUnit _ | WT.TBool _ | WT.TInt _ | WT.TInt8 _ | WT.TUInt8 _ | WT.TInt16 _
  | WT.TUInt16 _ | WT.TInt32 _ | WT.TUInt32 _ | WT.TInt64 _ | WT.TUInt64 _
  | WT.TInt128 _ | WT.TUInt128 _ | WT.TFloat _ | WT.TChar _ | WT.TString _
  | WT.TDateTime _ | WT.TUuid _ | WT.TBlob _ ->
      found

let[@warning "-4"] resolveWrittenType ?(preserveSourceNames = false)
    internalAccess types modulePath typeParams reference =
  let rec convert seen path parameters syntax =
    typeReference (resolveCustom seen path) parameters syntax
  and resolveCustom seen path modules name args =
    match (internalAccess.compilerSource, modules, name, args) with
    | true, [], "RawPtr", [] -> Ok AST.TInternalRawPtr
    | false, [], "RawPtr", [] ->
        Error "RawPtr is reserved for compiler-internal source"
    | _, [], "Stream", [ element ] -> Ok (AST.TStream element)
    | _ -> (
        let segments = modules @ [ name ] in
        let spelling = String.concat "." segments in
        match
          List.find_map
            (fun candidate ->
              Option.map
                (fun metadata -> (candidate, metadata))
                (M.find_opt candidate types))
            (NameResolution.candidateSpellings NameResolution.Type path spelling)
        with
        | found
          when hiddenInternal internalAccess segments (Option.map fst found) ->
            Error (internalNameError segments)
        | None -> Error ("Unknown type '" ^ spelling ^ "'")
        | Some (canonical, entry)
          when List.length entry.params <> List.length args ->
            Error
              ("Type '" ^ canonical ^ "' expects "
              ^ string_of_int (List.length entry.params)
              ^ " arguments, got "
              ^ string_of_int (List.length args))
        | Some (canonical, entry) -> (
            match (entry.kind, entry.definition) with
            | RecordKind, _ -> Ok (AST.TRecord (canonical, args))
            | SumKind, _ -> Ok (AST.TSum (canonical, args))
            | AliasKind, WT.TDAlias target ->
                if S.mem canonical seen then
                  Error ("Cyclic type alias '" ^ canonical ^ "'")
                else
                  let substitute =
                    Types.applyTypeArguments
                      (M.of_list (List.combine entry.params args))
                  in
                  let preserve typ =
                    if preserveSourceNames && Option.is_some entry.sameAs then
                      match typ with
                      | AST.TRecord (_, args) -> AST.TRecord (canonical, args)
                      | AST.TSum (_, args) -> AST.TSum (canonical, args)
                      | _ -> typ
                    else typ
                  in
                  map
                    (fun typ -> preserve (substitute typ))
                    (convert (S.add canonical seen) entry.path
                       (S.of_list entry.params) target)
            | AliasKind, _ ->
                Crash.crash "Alias type entry has no alias definition"))
  in
  convert S.empty modulePath typeParams reference

let findNamedType globals (name : WT.qualifiedTypeIdentifier) =
  let segments =
    List.map
      (fun ((identifier : WT.identifier), _) -> identifier.WT.name)
      name.WT.modules
    @ [ name.WT.typ.WT.name ]
  in
  let spelling = String.concat "." segments in
  match
    List.find_map
      (fun canonical ->
        Option.map
          (fun entry -> (canonical, entry))
          (M.find_opt canonical globals.types))
      (NameResolution.candidateSpellings NameResolution.Type globals.modulePath
         spelling)
  with
  | found
    when hiddenInternal globals.internalAccess segments (Option.map fst found)
    ->
      Error (internalNameError segments)
  | Some found -> Ok found
  | None -> Error ("Unknown type '" ^ spelling ^ "'")

let[@warning "-4"] resolveNamedType globals expected
    (name : WT.qualifiedTypeIdentifier) inferredArgs =
  bind (findNamedType globals name) (fun (canonical, entry) ->
      bind
        (ResultList.traverse
           (resolveWrittenType globals.internalAccess globals.types
              globals.modulePath S.empty)
           name.WT.typeArgs)
        (fun givenArgs ->
          let args =
            match (givenArgs, expected, inferredArgs) with
            | [], Some wanted, Some inferred
              when Unification.containsTVar wanted ->
                inferred
            | [], Some (AST.TRecord (_, wantedArgs)), Some inferred
            | [], Some (AST.TSum (_, wantedArgs)), Some inferred
              when List.length wantedArgs <> List.length entry.params ->
                inferred
            | [], Some (AST.TRecord (wanted, inferred)), _
            | [], Some (AST.TSum (wanted, inferred)), _
              when wanted = canonical ->
                inferred
            | [], _, Some inferred -> inferred
            | _ -> givenArgs
          in
          if List.length args <> List.length entry.params then
            Error
              ("Type '" ^ canonical ^ "' expects "
              ^ string_of_int (List.length entry.params)
              ^ " arguments, got "
              ^ string_of_int (List.length args))
          else
            match entry.definition with
            | WT.TDAlias target ->
                bind
                  (map
                     (Types.applyTypeArguments
                        (M.of_list (List.combine entry.params args)))
                     (resolveWrittenType globals.internalAccess globals.types
                        entry.path (S.of_list entry.params) target))
                  (function
                    | AST.TRecord (targetName, targetArgs)
                    | AST.TSum (targetName, targetArgs) -> (
                        match M.find_opt targetName globals.types with
                        | Some targetEntry ->
                            Ok (targetName, targetEntry, targetArgs)
                        | None -> Error ("Unknown type '" ^ targetName ^ "'"))
                    | _ -> Ok (canonical, entry, args))
            | _ -> Ok (canonical, entry, args)))

let[@warning "-4"] recordFields internalAccess types entry args =
  match entry.definition with
  | WT.TDRecord fields ->
      let substitution = M.of_list (List.combine entry.params args) in
      ResultList.traverse
        (fun ((field : WT.recordFieldSyntax), _) ->
          map
            (fun typ ->
              (snd field.WT.name, Types.applyTypeArguments substitution typ))
            (resolveWrittenType internalAccess types entry.path
               (S.of_list entry.params) field.WT.typ))
        fields
  | _ -> Error "Expected a record type"

module KeyTypeSet = Set.Make (struct
  type t = AST.semanticType

  let compare = AST.compareSemanticType
end)

let[@warning "-4"] dictKeyAdmissibleType globals typ =
  let rec check seen typ =
    if KeyTypeSet.mem typ seen then true
    else
      let seen = KeyTypeSet.add typ seen in
      let all = List.for_all (check seen) in
      match typ with
      | AST.TFunction _ | AST.TStream _ | AST.TInternalRawPtr | AST.TNever ->
          false
      | AST.TList inner -> check seen inner
      | AST.TTuple args -> all args
      | AST.TDict (key, value) -> all [ key; value ]
      | AST.TRecord (name, args) | AST.TSum (name, args) -> (
          match M.find_opt name globals.types with
          | None -> false
          | Some entry -> (
              let fields =
                match entry.definition with
                | WT.TDRecord _ ->
                    Result.map (List.map snd)
                      (recordFields globals.internalAccess globals.types entry
                         args)
                | WT.TDEnum cases ->
                    let subst = M.of_list (List.combine entry.params args) in
                    ResultList.traverse
                      (fun (field : WT.enumFieldSyntax) ->
                        Result.map
                          (Types.applyTypeArguments subst)
                          (resolveWrittenType globals.internalAccess
                             globals.types entry.path (S.of_list entry.params)
                             field.WT.typ))
                      (List.concat_map
                         (fun (_, (case : WT.enumCaseSyntax)) -> case.WT.fields)
                         cases)
                | WT.TDAlias target ->
                    Result.map
                      (fun typ -> [ typ ])
                      (resolveWrittenType globals.internalAccess globals.types
                         entry.path (S.of_list entry.params) target)
              in
              match fields with Ok fields -> all fields | Error _ -> false))
      | _ -> true
  in
  check KeyTypeSet.empty typ

module TypePairSet = Set.Make (struct
  type t = AST.semanticType * AST.semanticType

  let compare (a, b) (c, d) =
    let order = AST.compareSemanticType a c in
    if order = 0 then AST.compareSemanticType b d else order
end)

(* Equality and dictionary keys use the field layout, even when source record
   declarations have different names. Keep ordinary assignments nominal. *)
let[@warning "-4"] structuralEqualityCompatible globals left right =
  let rec compatible seen left right =
    if Option.is_some (Unification.reconcileTypes None left right) then true
    else if TypePairSet.mem (left, right) seen then true
    else
      let seen = TypePairSet.add (left, right) seen in
      match (left, right) with
      | AST.TRecord (leftName, leftArgs), AST.TRecord (rightName, rightArgs)
        -> (
          let fields name args =
            Option.bind (M.find_opt name globals.types) (fun entry ->
                Result.to_option
                  (recordFields globals.internalAccess globals.types entry args))
          in
          match (fields leftName leftArgs, fields rightName rightArgs) with
          | Some leftFields, Some rightFields
            when List.length leftFields = List.length rightFields ->
              let rightByName = M.of_list rightFields in
              List.for_all
                (fun (name, typ) ->
                  Option.fold ~none:false ~some:(compatible seen typ)
                    (M.find_opt name rightByName))
                leftFields
          | _ -> false)
      | _ -> false
  in
  compatible TypePairSet.empty left right

let[@warning "-4"] convertStructuralRecord globals targetType actualType
    expression symbols =
  let rec convert target actual value symbols =
    if Option.is_some (Unification.reconcileTypes None target actual) then
      Ok (value, symbols)
    else
      match (target, actual) with
      | ( AST.TRecord (targetName, targetArgs),
          AST.TRecord (actualName, actualArgs) ) -> (
          match
            ( M.find_opt targetName globals.types,
              M.find_opt actualName globals.types )
          with
          | Some targetEntry, Some actualEntry ->
              bind
                (recordFields globals.internalAccess globals.types targetEntry
                   targetArgs) (fun targetFields ->
                  bind
                    (recordFields globals.internalAccess globals.types
                       actualEntry actualArgs) (fun actualFields ->
                      let actualByName =
                        M.of_list
                          (List.mapi
                             (fun index (name, typ) -> (name, (index, typ)))
                             actualFields)
                      in
                      let binding, afterBinding =
                        WrittenCheckingState.allocateBinding
                          "__structural_record" symbols
                      in
                      let typeId, afterType =
                        WrittenCheckingState.internType targetName afterBinding
                      in
                      let result =
                        List.fold_left
                          (fun state (targetIndex, (fieldName, fieldType)) ->
                            bind state (fun (reversed, currentSymbols) ->
                                match M.find_opt fieldName actualByName with
                                | None ->
                                    Error
                                      ("Record field '" ^ fieldName
                                     ^ "' is missing")
                                | Some (actualIndex, actualFieldType) ->
                                    let sourceField, afterSource =
                                      WrittenCheckingState.internField
                                        actualName fieldName actualIndex
                                        currentSymbols
                                    in
                                    bind
                                      (convert fieldType actualFieldType
                                         (CheckedAST.RecordAccess
                                            ( CheckedAST.Local binding,
                                              sourceField ))
                                         afterSource)
                                      (fun (converted, afterValue) ->
                                        let targetField, afterTarget =
                                          WrittenCheckingState.internField
                                            targetName fieldName targetIndex
                                            afterValue
                                        in
                                        Ok
                                          ( (targetField, converted) :: reversed,
                                            afterTarget ))))
                          (Ok ([], afterType))
                          (List.mapi
                             (fun index value -> (index, value))
                             targetFields)
                      in
                      bind result (fun (reversed, finalSymbols) ->
                          map
                            (fun fields ->
                              let reference : CheckedAST.recordReference =
                                {
                                  CheckedAST.typeId;
                                  typeArgs =
                                    List.map CheckedAST.checkedType targetArgs;
                                }
                              in
                              ( CheckedAST.Let
                                  ( CheckedAST.LPVariable binding,
                                    value,
                                    CheckedAST.RecordLiteral (reference, fields)
                                  ),
                                finalSymbols ))
                            (CheckedAST.completeRecordFields typeId
                               (List.length targetFields) (List.rev reversed)))))
          | _ -> Error "Unknown structural record type")
      | _ ->
          Error
            ("Cannot structurally convert " ^ typeText actual ^ " to "
           ^ typeText target)
  in
  convert targetType actualType expression symbols

let tooFewArgumentsForFn name expected actual =
  Types.formatValueArgumentArityError name expected actual
  ^ "; to supply the rest later, write a lambda"

let tooFewArgumentsForLambda expected actual =
  Types.formatValueArgumentArityError "Lambda" expected actual
  ^
  if actual = 1 then
    "; a tuple is one argument, taken apart with `fun((a, b)) -> ...`"
  else ""

(* The raise comes first; the lambda after it is never reached and only keeps
   the expression's lowered type a function, so a later call still lowers. *)
let[@warning "-4"] raiseAsFunction message typ =
  match typ with
  | AST.TFunction (parameter :: parameters, return) ->
      let wildcard typ =
        {
          CheckedAST.pattern = CheckedAST.LPWildcard;
          typ = CheckedAST.checkedType typ;
        }
      in
      CheckedAST.Sequence
        ( CheckedAST.RuntimeError message,
          CheckedAST.Lambda
            ( NonEmptyList.fromList (List.map wildcard (parameter :: parameters)),
              Some (CheckedAST.checkedType return),
              CheckedAST.RuntimeError message ) )
  | _ -> CheckedAST.RuntimeError message

(* English.articleFor, as the interpreter's errors pick "a" or "an". *)
let rec articleFor word =
  let length = String.length word in
  if length = 0 then ""
  else
    let first = word.[0] in
    let letter =
      (first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z')
    in
    if length > 1 && not letter then articleFor (String.sub word 1 (length - 1))
    else if String.contains "AEIOUaeiou" first then
      let lower = String.lowercase_ascii word in
      if
        List.exists
          (fun prefix -> String.starts_with ~prefix lower)
          [ "uni"; "uint"; "uuid"; "url"; "use"; "usu"; "uti"; "eu" ]
      then "a"
      else "an"
    else "a"

let withArticle typ =
  let text = typeText typ in
  articleFor text ^ " " ^ text

let ordinal n =
  let lastTwo = abs n mod 100 in
  string_of_int n
  ^
  if lastTwo >= 11 && lastTwo <= 13 then "th"
  else match lastTwo mod 10 with 1 -> "st" | 2 -> "nd" | 3 -> "rd" | _ -> "th"

(* Deduplicated nominal types share a representation. Use their source names
   in call diagnostics by resolving the declared annotation only on failure. *)
let argumentMismatch globals name signature index wanted actual value =
  let sourceType =
    let ( let* ) = Option.bind in
    let* path, annotations = signature.parameterAnnotations in
    let* annotation = Option.join (List.nth_opt annotations index) in
    let typeParams = S.of_list (collectWrittenTypeParams [] annotation) in
    let resolve ?preserveSourceNames annotation =
      resolveWrittenType ?preserveSourceNames globals.internalAccess
        globals.types path typeParams annotation
    in
    let* semantic = Result.to_option (resolve annotation) in
    let* display =
      Result.to_option (resolve ~preserveSourceNames:true annotation)
    in
    let* arguments =
      Result.to_option (Unification.matchTypes semantic wanted)
    in
    Some (Types.applyTypeArguments (M.of_list arguments) display)
  in
  let parameter =
    Option.fold ~none:""
      ~some:(fun name -> " `" ^ name ^ "`")
      (List.nth_opt signature.parameterNames index)
  in
  let hint =
    if wanted = AST.TString && actual <> AST.TString then
      ". Try wrapping it with `Stdlib.display`."
    else ""
  in
  name ^ "'s "
  ^ ordinal (index + 1)
  ^ " parameter" ^ parameter ^ " expects "
  ^ typeText (Option.value ~default:wanted sourceType)
  ^ ", but got " ^ typeText actual ^ value ^ hint

let unboundVariable name =
  "There is no variable named `" ^ name ^ "`"
  ^
  if List.mem name [ "null"; "nil"; "undefined" ] then
    ". Dark has no null: a value that may be missing is an Option, `None` or \
     `Some(x)`"
  else ""

type failure =
  AST.semanticType ->
  CheckedAST.expr ->
  string option ->
  WrittenCheckingState.t ->
  CheckedAST.expr * WrittenCheckingState.t

let raising message : failure =
 fun _ _ _ symbols -> (CheckedAST.StringLiteral message, symbols)

let showing before typ value rendered after symbols =
  match rendered with
  | Some text -> (CheckedAST.StringLiteral (before ^ text ^ after), symbols)
  | None ->
      let render, symbols =
        WrittenCheckingState.internFunction "Darklang.Stdlib.Test.__renderValue"
          symbols
      in
      let shown =
        CheckedAST.TypeApp
          ( render,
            CheckedAST.checkedTypeArgs [ typ ],
            NonEmptyList.singleton value )
      in
      ( CheckedAST.InterpolatedString
          [
            CheckedAST.StringText before;
            CheckedAST.StringExpr shown;
            CheckedAST.StringText after;
          ],
        symbols )

(* a raise at [typ], so lowering sees the type the code around it expects *)
let raiseAt typ message symbols =
  let raise, symbols =
    WrittenCheckingState.internFunction "Darklang.Stdlib.__raise" symbols
  in
  ( CheckedAST.TypeApp
      (raise, CheckedAST.checkedTypeArgs [ typ ], NonEmptyList.singleton message),
    symbols )

let defer check symbols wanted expression first (failure : failure) =
  match first with
  | Ok _ -> first
  | Error _ -> (
      match check symbols None expression with
      | Error _ -> first
      | Ok (actual, value, symbols) ->
          let symbols =
            WrittenCheckingState.defaultRelatedIntegers [ wanted; actual ]
              symbols
          in
          let actual = WrittenCheckingState.resolve symbols actual in
          let wanted = WrittenCheckingState.resolve symbols wanted in
          if
            actual = AST.TNever
            || Option.is_some (Unification.reconcileTypes None wanted actual)
          then first
          else
            let binding, symbols =
              WrittenCheckingState.allocateBinding "deferred" symbols
            in
            let message, symbols =
              failure actual (CheckedAST.Local binding)
                (diagnosticLiteral symbols value)
                symbols
            in
            let raise, symbols = raiseAt wanted message symbols in
            Ok
              ( wanted,
                CheckedAST.Let (CheckedAST.LPVariable binding, value, raise),
                symbols ))
