(* PackageManager.ml - Hosted package resolution and persistent response cache.
   Resolves the same ProgramTypes package declarations exposed by Matter's
   package-manager HTTP API and renders them as compiler package source units. *)
[@@@warning "-4-30"]

type config = {
  server : string;
  cachePath : string option;
  readsPath : string option;
}

type resolvedSource = { name : string; source : string }

type itemKind =
  | PackageType
  | PackageValue
  | PackageFunction
  | PackageTrait
  | PackageImpl

type locatedEntity = {
  kind : itemKind;
  hash : string;
  location : string;
  json : string;
}

type fetchResult = Found of string | Missing

let ( let* ) = Result.bind
let ( let+ ) result f = Result.map f result

let message = function
  | Failure text
  | Invalid_argument text
  | Yojson.Json_error text
  | Sqlite3.SqliteError text
  | Sqlite3.Error text ->
      text
  | Unix.Unix_error (error, _, _) -> Unix.error_message error
  | ex -> Printexc.to_string ex

(* Package expression trees have a finite nesting bound. The interpreter's
   parser caps expressions at depth 200 and each expression level costs
   several JSON levels ({"EApply":[..., [ ...), and a module inventory wraps
   bodies in a few more, so the bound must sit well above 4 * 200. Raw JSON
   keeps numeric literal spellings, including integers wider than OCaml's
   int. *)
let maxJsonDepth = 8192

let parse source =
  let depth = ref 0 and quoted = ref false and escaped = ref false in
  String.iter
    (fun c ->
      if !quoted then (
        if !escaped then escaped := false
        else if c = '\\' then escaped := true
        else if c = '"' then quoted := false)
      else
        match c with
        | '"' -> quoted := true
        | '[' | '{' ->
            incr depth;
            if !depth > maxJsonDepth then
              raise
                (Yojson.Json_error
                   ("Package JSON exceeds nesting depth "
                  ^ string_of_int maxJsonDepth))
        | ']' | '}' -> decr depth
        | _ -> ())
    source;
  let json = Yojson.Raw.from_string source in
  let rec validate = function
    | `Assoc fields -> List.iter (fun (_, value) -> validate value) fields
    | `List values -> List.iter validate values
    | `Floatlit ("NaN" | "Infinity" | "-Infinity") ->
        raise (Yojson.Json_error "Package JSON contains a non-finite number")
    | `Null | `Bool _ | `Intlit _ | `Floatlit _ | `Stringlit _ -> ()
  in
  validate json;
  json

(* Package answers persist in [cacheDirectory]/packages.sqlite3; with no
   directory they last only as long as the process. [readsPath] is appended
   every server path the compile reads, cached or not. *)
let config ?readsPath ~server ~cacheDirectory () =
  {
    server;
    cachePath =
      Option.map
        (fun directory -> Filename.concat directory "packages.sqlite3")
        cacheDirectory;
    readsPath;
  }

let kindPath = function
  | PackageType -> "type"
  | PackageValue -> "value"
  | PackageFunction -> "function"
  | PackageTrait -> "trait"
  | PackageImpl -> "impl"

let allKinds =
  [ PackageType; PackageValue; PackageFunction; PackageTrait; PackageImpl ]

let rec createDirectory path =
  if path <> "" && not (Sys.file_exists path) then (
    let parent = Filename.dirname path in
    if parent <> path then createDirectory parent;
    try Unix.mkdir path 0o777
    with Unix.Unix_error (Unix.EEXIST, _, _) when Sys.is_directory path -> ())

let withCache (config : config) none action =
  match config.cachePath with
  | None -> Ok none
  | Some cachePath -> (
      try
        let directory = Filename.dirname cachePath in
        if directory <> "" then createDirectory directory;
        action cachePath
      with ex ->
        Error ("Package cache '" ^ cachePath ^ "' failed: " ^ message ex))

let cacheRead config key =
  withCache config None (fun cachePath ->
      match PackageIO.cacheRead cachePath key with
      | None -> Ok None
      | Some (200, body) -> Ok (Some (Found body))
      | Some (404, _) -> Ok (Some Missing)
      | Some (status, _) ->
          Error
            ("Package cache contains unsupported HTTP status "
           ^ string_of_int status ^ " for " ^ key))

let cacheWrite config key result =
  withCache config () (fun cachePath ->
      let status, body =
        match result with Found body -> (200, body) | Missing -> (404, "")
      in
      PackageIO.cacheWrite cachePath key status body;
      Ok ())

(* Answers already read from the package server in this process, by URL. One
   process treats the server as unchanging, so `--check` over many names reads
   each module listing once rather than once per name; a module listing from an
   interpreter-sized store takes seconds. Failures are not kept. *)
let networkAnswers : (string, fetchResult) Hashtbl.t = Hashtbl.create 256

let requestNetwork client config path =
  let uri =
    Uri.to_string
      (Uri.resolve "http" (Uri.of_string config.server) (Uri.of_string path))
  in
  match Hashtbl.find_opt networkAnswers uri with
  | Some answer -> Ok answer
  | None -> (
      try
        let status, body = PackageIO.get client uri in
        let answer =
          if status >= 200 && status <= 299 then Ok (Found body)
          else if status = 404 then Ok Missing
          else
            Error
              ("Package server GET " ^ uri ^ " returned " ^ string_of_int status
             ^ ": " ^ body)
        in
        Result.iter (Hashtbl.replace networkAnswers uri) answer;
        answer
      with ex -> Error ("Package server GET " ^ uri ^ " failed: " ^ message ex))

(* `dark compile` serves each compile on a fresh port with a one-time password,
   so neither is part of the key. *)
let cacheKey config path =
  let server =
    Uri.to_string
      (Uri.with_port
         (Uri.with_userinfo (Uri.of_string config.server) None)
         None)
  in
  let rec trim index =
    if index > 0 && server.[index - 1] = '/' then trim (index - 1) else index
  in
  String.sub server 0 (trim (String.length server)) ^ path

(* A caller that keeps a build can ask the server these paths again later and
   reuse the build only while every answer is the same. *)
let recordRead config path =
  match config.readsPath with
  | None -> Ok ()
  | Some file -> (
      try
        let channel =
          open_out_gen [ Open_wronly; Open_append; Open_creat ] 0o644 file
        in
        Fun.protect
          ~finally:(fun () -> close_out channel)
          (fun () -> output_string channel (path ^ "\n"));
        Ok ()
      with ex ->
        Error ("Writing package reads to '" ^ file ^ "' failed: " ^ message ex))

let fetchByHash client config path =
  let* () = recordRead config path in
  let key = cacheKey config path in
  let* cached = cacheRead config key in
  match cached with
  | Some result -> Ok result
  | None ->
      let* result = requestNetwork client config path in
      let+ () = cacheWrite config key result in
      result

let findByName client config path =
  let* () = recordRead config path in
  let key = cacheKey config path in
  match requestNetwork client config path with
  | Ok result ->
      let+ () = cacheWrite config key result in
      result
  | Error networkError -> (
      match cacheRead config key with
      | Ok (Some result) -> Ok result
      | Ok None -> Error networkError
      | Error cacheError -> Error (networkError ^ "; " ^ cacheError))

let objectFields = function `Assoc fields -> fields | _ -> []
let tryField name element = List.assoc_opt name (objectFields element)
let arrayItems = function `List values -> values | _ -> []

let enumCase = function
  | `Assoc [ (name, `List fields) ] -> Ok (name, fields)
  | element ->
      Error ("Expected a package enum, got " ^ Yojson.Raw.to_string element)

let stringValue = function
  | `Stringlit literal -> (
      match Yojson.Basic.from_string literal with
      | `String value -> Ok value
      | _ -> Crash.crash "JSON string literal decoded as another kind")
  | element -> Error ("Expected a string, got " ^ Yojson.Raw.to_string element)

(* The interpreter saves `$"{value}"` as `{Darklang.Stdlib.Display.display(value)}`, a call the
   parser adds and the interpreter answers through `inspect` when the type has no Display. Its
   original name is the full one, which a call someone wrote never has. Rendered back as
   `{value}`, so the value shows as interpolation does here: Display when the type has one,
   otherwise inspect. *)
let implicitDisplayArgument element =
  let implicit = [ "Darklang"; "Stdlib"; "Display"; "display" ] in
  match enumCase element with
  | Ok ("EApply", [ _; fn; typeArgs; args ]) when arrayItems typeArgs = [] -> (
      match (enumCase fn, arrayItems args) with
      | Ok ("EFnName", _ :: name :: _), [ value ] -> (
          match Option.map arrayItems (tryField "originalName" name) with
          | Some parts
            when List.map
                   (fun part ->
                     match stringValue part with
                     | Ok text -> text
                     | Error _ -> "")
                   parts
                 = implicit ->
              value
          | _ -> element)
      | _ -> element)
  | _ -> element

let booleanValue = function
  | `Bool value -> Ok value
  | element -> Error ("Expected a boolean, got " ^ Yojson.Raw.to_string element)

let numberText = function
  | `Intlit text | `Floatlit text -> Ok text
  | element -> Error ("Expected a number, got " ^ Yojson.Raw.to_string element)

(* A hosted item that uses a language feature this compiler has no lowering for
   is refused with a reason naming that feature, so a package audit can report
   "can't compile: uses X" instead of a decoding failure. *)
let unsupportedFeature feature =
  Error
    ("can't compile: uses " ^ feature ^ ", which this compiler does not support")

let argumentIndex = function
  | `Intlit text -> Option.map Int32.to_int (Int32.of_string_opt text)
  | _ -> None

let replace oldText newText text =
  let output = Buffer.create (String.length text) in
  let rec loop index =
    if index < String.length text then
      if
        index + String.length oldText <= String.length text
        && String.sub text index (String.length oldText) = oldText
      then (
        Buffer.add_string output newText;
        loop (index + String.length oldText))
      else (
        Buffer.add_char output text.[index];
        loop (index + 1))
  in
  loop 0;
  Buffer.contents output

let escapedStringContents text =
  text |> replace "\\" "\\\\" |> replace "\"" "\\\"" |> replace "\n" "\\n"
  |> replace "\r" "\\r" |> replace "\t" "\\t"

let quoted text = "\"" ^ escapedStringContents text ^ "\""

let charLiteral text =
  "'"
  ^ (text |> replace "\\" "\\\\" |> replace "'" "\\'" |> replace "\n" "\\n"
   |> replace "\r" "\\r" |> replace "\t" "\\t")
  ^ "'"

let parseHashJson json =
  try
    let* name, fields = enumCase (parse json) in
    match (name, fields) with
    | "Hash", [ value ] -> stringValue value
    | _ -> Error ("Package find returned an invalid hash: " ^ json)
  with ex -> Error ("Package find returned invalid JSON: " ^ message ex)

let locationName element =
  match
    ( tryField "owner" element,
      tryField "modules" element,
      tryField "name" element )
  with
  | Some owner, Some modules, Some name ->
      let* owner = stringValue owner in
      let* modules = ResultList.mapResults stringValue (arrayItems modules) in
      let+ leaf = stringValue name in
      String.concat "." ((owner :: modules) @ [ leaf ])
  | _ -> Error ("Invalid package location: " ^ Yojson.Raw.to_string element)

let writtenBuiltin element =
  match Option.map arrayItems (tryField "originalName" element) with
  | Some [ owner; name ] -> (
      match (stringValue owner, stringValue name) with
      | Ok "Builtin", Ok name -> Some ("Builtin." ^ name)
      | _ -> None)
  | _ -> None

let resolvedName element =
  match
    ( writtenBuiltin element,
      tryField "resolved" element,
      tryField "originalName" element )
  with
  (* A call written `Builtin.negate` is the builtin, however it was saved: the
     interpreter can save it resolved to the trait method of the same name,
     with the calling impl fn itself as the chosen implementation. *)
  | Some builtin, _, _ -> Ok builtin
  | None, Some resolved, Some originalName -> (
      let* name, fields = enumCase resolved in
      match (name, fields) with
      | "Ok", [ value ] -> (
          (* A trait method call resolves to its trait's location; the call
             names the method under it, `Darklang.Stdlib.Display.display`,
             and the compiler dispatches it. *)
          let traitMethod =
            match Option.map enumCase (tryField "name" value) with
            | Some (Ok ("TraitMethod", [ method_ ])) -> (
                match Option.map stringValue (tryField "method_" method_) with
                | Some (Ok name) -> Some name
                | _ -> None)
            | _ -> None
          in
          let withMethod name =
            match traitMethod with
            | Some method_ -> name ^ "." ^ method_
            | None -> name
          in
          match tryField "location" value with
          | Some `Null | None ->
              let+ names =
                ResultList.mapResults stringValue (arrayItems originalName)
              in
              String.concat "." names
          | Some location -> Result.map withMethod (locationName location))
      | "Error", _ ->
          let+ names =
            ResultList.mapResults stringValue (arrayItems originalName)
          in
          String.concat "." names
      | _ ->
          Error ("Invalid package resolution: " ^ Yojson.Raw.to_string resolved)
      )
  | _ ->
      Error ("Invalid package name resolution: " ^ Yojson.Raw.to_string element)

let recordedChoice = function
  | None -> Ok None
  | Some choice -> (
      let* kind, fields = enumCase choice in
      match kind, fields with
      | "Unknown", [] -> Ok None
      | "FromTypeParam", [ param ] ->
          let+ param = stringValue param in
          Some (HostedTraitCalls.FromTypeParam param)
      | "Chosen", [ resolved ] -> (
          match tryField "name" resolved with
          | None -> Error "Saved trait method is missing its function hash"
          | Some name ->
              let* hash = parseHashJson (Yojson.Raw.to_string name) in
              let+ location =
                match tryField "location" resolved with
                | None | Some `Null -> Ok None
                | Some location -> Result.map Option.some (locationName location)
              in
              Some (HostedTraitCalls.Chosen { HostedTraitCalls.hash; location })
          )
      | _ -> Error "Invalid saved trait method choice")

let recordedTarget element =
  let+ choice = recordedChoice element in
  match choice with
  | Some (HostedTraitCalls.Chosen target) -> Some target
  | _ -> None

let nameChoice element =
  if Option.is_some (writtenBuiltin element) then None
  else
    match Option.map enumCase (tryField "resolved" element) with
    | Some (Ok ("Ok", [ resolved ])) -> (
        match Option.map enumCase (tryField "name" resolved) with
        | Some (Ok ("TraitMethod", [ method_ ])) -> tryField "implFn" method_
        | _ -> None)
    | _ -> None

let rec renderType element =
  let* name, fields = enumCase element in
  let unary label =
    match fields with
    | [ inner ] ->
        let+ typ = renderType inner in
        label ^ "<" ^ typ ^ ">"
    | _ -> Error ("Invalid " ^ name ^ " type")
  in
  match (name, fields) with
  (* Written with its quote, so a capitalized parameter (`'Ok` in
     `impl Display for Result<'Ok, 'Err>`) is not read as a type name. *)
  | "TVariable", [ value ] ->
      let+ name = stringValue value in
      if String.starts_with ~prefix:"'" name then name else "'" ^ name
  | ( ( "TUnit" | "TBool" | "TInt8" | "TUInt8" | "TInt16" | "TUInt16" | "TInt32"
      | "TUInt32" | "TInt64" | "TUInt64" | "TInt128" | "TUInt128" | "TChar"
      | "TString" | "TDateTime" | "TUuid" | "TBlob" | "TBigInt" | "TBytes"
      | "TFloat64" | "TFloat32" | "TDecimal" ),
      [] ) ->
      Ok (String.sub name 1 (String.length name - 1))
  | "TStream", _ -> unary "Stream"
  | "TList", _ -> unary "List"
  | "TDB", _ -> unary "DB"
  | "TDict", [ key; value ] ->
      let* key = renderType key in
      let+ value = renderType value in
      "Dict<" ^ key ^ ", " ^ value ^ ">"
  | "TTuple", [ first; second; rest ] ->
      let+ values =
        ResultList.mapResults renderType (first :: second :: arrayItems rest)
      in
      "(" ^ String.concat " * " values ^ ")"
  | "TFn", [ parameters; result ] ->
      let* parameters =
        ResultList.mapResults renderType (arrayItems parameters)
      in
      let+ result = renderType result in
      "(" ^ String.concat " -> " (parameters @ [ result ]) ^ ")"
  | "TCustomType", [ name; typeArgs ] ->
      let* name = resolvedName name in
      let+ args = ResultList.mapResults renderType (arrayItems typeArgs) in
      name ^ if args = [] then "" else "<" ^ String.concat ", " args ^ ">"
  | _ -> unsupportedFeature ("the package type " ^ name)

let rec renderLetPattern element =
  let* name, fields = enumCase element in
  match (name, fields) with
  | "LPUnit", [ _ ] -> Ok "()"
  | "LPWildcard", [ _ ] -> Ok "_"
  | "LPVariable", [ _; name ] -> stringValue name
  | "LPTuple", [ _; first; second; rest ] ->
      let+ values =
        ResultList.mapResults renderLetPattern
          (first :: second :: arrayItems rest)
      in
      "(" ^ String.concat ", " values ^ ")"
  | _ -> unsupportedFeature ("the let pattern " ^ name)

let scalar suffix value =
  let+ number = numberText value in
  number ^ suffix

let floatText sign whole part =
  let* sign, _ = enumCase sign in
  let* whole = stringValue whole in
  let+ part = stringValue part in
  (if sign = "Negative" then "-" else "") ^ whole ^ "." ^ part

(* A record field named by a keyword (`type`) is written in backticks. *)
let fieldName name =
  NameSyntax.formatIdentifier (NameSyntax.identifierFromText name)

let rec renderMatchPattern element =
  let* name, fields = enumCase element in
  match (name, fields) with
  | "MPVariable", [ _; name ] -> stringValue name
  | "MPUnit", [ _ ] -> Ok "()"
  | "MPBool", [ _; value ] ->
      let+ value = booleanValue value in
      string_of_bool value
  | "MPInt8", [ _; value ] -> scalar "s8" value
  | "MPUInt8", [ _; value ] -> scalar "u8" value
  | "MPInt16", [ _; value ] -> scalar "s16" value
  | "MPUInt16", [ _; value ] -> scalar "u16" value
  | "MPInt32", [ _; value ] -> scalar "s32" value
  | "MPUInt32", [ _; value ] -> scalar "u32" value
  | "MPInt64", [ _; value ] -> numberText value
  | "MPInt64Suffixed", [ _; value ] -> scalar "s64" value
  | "MPUInt64", [ _; value ] -> scalar "u64" value
  | "MPInt128", [ _; value ] -> scalar "s128" value
  | "MPUInt128", [ _; value ] -> scalar "u128" value
  (* `z` keeps a BigInt a BigInt under either reading of a bare integer. *)
  | "MPInt", [ _; value ] | "MPBigInt", [ _; value ] -> scalar "z" value
  | "MPFloat64", [ _; sign; whole; part ] -> floatText sign whole part
  | "MPFloat64Suffixed", [ _; sign; whole; part ] ->
      let+ text = floatText sign whole part in
      text ^ "f64"
  | "MPFloat32", [ _; sign; whole; part ] ->
      let+ text = floatText sign whole part in
      text ^ "f32"
  | "MPDecimal", [ _; value ] ->
      let+ text = numberText value in
      text ^ "dec"
  | "MPAs", [ _; inner; name ] ->
      let* inner = renderMatchPattern inner in
      let+ name = stringValue name in
      "((" ^ inner ^ ") as " ^ name ^ ")"
  | "MPRecord", [ _; fields ] ->
      let field element =
        match arrayItems element with
        | [ name; pattern ] ->
            let* name = stringValue name in
            let+ pattern = renderMatchPattern pattern in
            fieldName name ^ " = " ^ pattern
        | _ -> Error "Invalid package record pattern field"
      in
      let+ fields = ResultList.mapResults field (arrayItems fields) in
      "{ " ^ String.concat ", " fields ^ " }"
  | "MPString", [ _; value ] ->
      let+ text = stringValue value in
      quoted text
  | "MPChar", [ _; value ] ->
      let+ text = stringValue value in
      charLiteral text
  | "MPList", [ _; values ] ->
      let+ values =
        ResultList.mapResults renderMatchPattern (arrayItems values)
      in
      "[" ^ String.concat ", " values ^ "]"
  | "MPListCons", [ _; head; tail ] ->
      let* head = renderMatchPattern head in
      let+ tail = renderMatchPattern tail in
      "(" ^ head ^ " :: " ^ tail ^ ")"
  | "MPTuple", [ _; first; second; rest ] ->
      let+ values =
        ResultList.mapResults renderMatchPattern
          (first :: second :: arrayItems rest)
      in
      "(" ^ String.concat ", " values ^ ")"
  | "MPEnum", [ _; name; values ] ->
      let* name = stringValue name in
      let+ values =
        ResultList.mapResults renderMatchPattern (arrayItems values)
      in
      name ^ if values = [] then "" else "(" ^ String.concat ", " values ^ ")"
  | "MPOr", [ _; values ] ->
      let+ values =
        ResultList.mapResults renderMatchPattern (arrayItems values)
      in
      String.concat " | " values
  | _ -> unsupportedFeature ("the match pattern " ^ name)

let infixInfo element =
  let* name, fields = enumCase element in
  match (name, fields) with
  | "BinOp", [ operation ] -> (
      match enumCase operation with
      | Ok ("BinOpAnd", []) -> Ok ("&&", None)
      | Ok ("BinOpOr", []) -> Ok ("||", None)
      | Ok (name, _) -> unsupportedFeature ("the binary operation " ^ name)
      | Error error -> Error error)
  | "InfixFnCall", [ operation ] -> (
      let open WrittenTypes in
      let* name, _ = enumCase operation in
      let* text, infix =
        match name with
        | "ArithmeticPlus" -> Ok ("+", Some ArithmeticPlus)
        | "ArithmeticMinus" -> Ok ("-", Some ArithmeticMinus)
        | "ArithmeticMultiply" -> Ok ("*", Some ArithmeticMultiply)
        | "ArithmeticDivide" -> Ok ("/", Some ArithmeticDivide)
        | "ArithmeticModulo" -> Ok ("%", Some ArithmeticModulo)
        | "ArithmeticPower" -> Ok ("**", Some ArithmeticPower)
        | "BitwiseAnd" -> Ok ("&", Some BitwiseAnd)
        | "BitwiseOr" -> Ok ("|", Some BitwiseOr)
        | "BitwiseXor" -> Ok ("^", Some BitwiseXor)
        | "ShiftLeft" -> Ok ("<<", Some ShiftLeft)
        | "ShiftRight" -> Ok (">>", Some ShiftRight)
        | "ComparisonGreaterThan" -> Ok (">", Some ComparisonGreaterThan)
        | "ComparisonGreaterThanOrEqual" -> Ok (">=", Some ComparisonGreaterThanOrEqual)
        | "ComparisonLessThan" -> Ok ("<", Some ComparisonLessThan)
        | "ComparisonLessThanOrEqual" -> Ok ("<=", Some ComparisonLessThanOrEqual)
        | "ComparisonEquals" -> Ok ("==", None)
        | "ComparisonNotEquals" -> Ok ("!=", None)
        | "StringConcat" -> Ok ("+", None)
        | _ -> unsupportedFeature ("the infix operator " ^ name)
      in
      let methodName =
        Option.bind infix (fun infix ->
            WrittenOperatorSupport.traitMethod (InfixFnCall infix))
        |> Option.map (fun (trait_, method_) -> trait_ ^ "." ^ method_)
      in
      Ok (text, methodName))
  | _ -> unsupportedFeature ("the infix " ^ name)

let infixText element = Result.map fst (infixInfo element)

(* The field counts renderExpr reads for each expression case, so a case whose
   shape changed upstream is reported as that, not as an unknown expression. *)
let expressionFieldCounts =
  List.map
    (fun name -> (name, (2, 2)))
    [
      "EBool";
      "EInt8";
      "EUInt8";
      "EInt16";
      "EUInt16";
      "EInt32";
      "EUInt32";
      "EInt64";
      "EUInt64";
      "EInt128";
      "EUInt128";
      "EBigInt";
      "EDecimal";
      "EUnwrap";
      "EChar";
      "EString";
      "EVariable";
      "EArg";
      "EValue";
      "EList";
      "EDict";
    ]
  @ [
      ("EUnit", (1, 1));
      ("ESelf", (1, 1));
      ("EFnName", (2, 4));
      ("EFloat64", (4, 4));
      ("EFloat32", (4, 4));
      ("ETuple", (4, 4));
      ("ELet", (5, 5));
      ("EInfix", (4, 5));
      ("EApply", (4, 4));
      ("ELambda", (3, 3));
      ("ERecord", (4, 4));
      ("ERecordFieldAccess", (3, 3));
      ("ERecordUpdate", (3, 3));
      ("EEnum", (5, 5));
      ("EMatch", (3, 3));
      ("EStatement", (3, 3));
      ("EPipe", (3, 3));
    ]

let unreadExpression name fields =
  match List.assoc_opt name expressionFieldCounts with
  | Some (low, high) ->
      Error
        (Printf.sprintf
           "can't compile: %s has %d fields; this compiler reads %s" name
           (List.length fields)
           (if low = high then string_of_int low
            else string_of_int low ^ "–" ^ string_of_int high))
  | None -> unsupportedFeature ("the expression " ^ name)

let packageFunctionRef element =
  match Option.map enumCase (tryField "resolved" element) with
  | Some (Ok ("Ok", [ resolved ])) -> (
      match Option.map enumCase (tryField "name" resolved) with
      | Some (Ok ("Package", [ hash ])) ->
          let* hash = parseHashJson (Yojson.Raw.to_string hash) in
          let+ location =
            match tryField "location" resolved with
            | None | Some `Null -> Ok None
            | Some location -> Result.map Option.some (locationName location)
          in
          let target = { HostedTraitCalls.hash; location } in
          Some target
      | _ -> Ok None)
  | _ -> Ok None

let rec renderExprWithSaved saved reference parameters selfName element =
  let recurse = renderExprWithSaved saved reference parameters selfName in
  let named callee bounds =
    let* name = resolvedName callee in
    let* choice = recordedChoice (nameChoice callee) in
    match choice with
    | None -> reference callee bounds name
    | Some choice ->
        let+ target = saved name choice in
        Option.value ~default:name target
  in
  let infix operator choice =
    let* text, methodName = infixInfo operator in
    let* choice = recordedChoice choice in
    match (methodName, choice) with
    | _, None -> Ok (text, None)
    | Some methodName, Some choice ->
        let+ target = saved methodName choice in
        (text, target)
    | None, Some _ -> Error "Saved trait choice on an operator without a trait"
  in
  let renderMany = ResultList.mapResults recurse in
  let typedName name typeArgs =
    let+ types = ResultList.mapResults renderType (arrayItems typeArgs) in
    if types = [] then name else name ^ "<" ^ String.concat ", " types ^ ">"
  in
  let application name typeArgs args =
    let* name = typedName name typeArgs in
    let+ args = renderMany (arrayItems args) in
    if args = [] then name else name ^ "(" ^ String.concat ", " args ^ ")"
  in
  let* name, fields = enumCase element in
  match (name, fields) with
  | "EUnit", [ _ ] -> Ok "()"
  | "EBool", [ _; value ] ->
      let+ value = booleanValue value in
      string_of_bool value
  | "EInt8", [ _; value ] -> scalar "s8" value
  | "EUInt8", [ _; value ] -> scalar "u8" value
  | "EInt16", [ _; value ] -> scalar "s16" value
  | "EUInt16", [ _; value ] -> scalar "u16" value
  | "EInt32", [ _; value ] -> scalar "s32" value
  | "EUInt32", [ _; value ] -> scalar "u32" value
  | "EInt64", [ _; value ] -> numberText value
  | "EInt64Suffixed", [ _; value ] -> scalar "s64" value
  | "EUInt64", [ _; value ] -> scalar "u64" value
  | "EInt128", [ _; value ] -> scalar "s128" value
  | "EUInt128", [ _; value ] -> scalar "u128" value
  | "EBigInt", [ _; value ] -> scalar "z" value
  | "EFloat64", [ _; sign; whole; part ] -> floatText sign whole part
  | "EFloat64Suffixed", [ _; sign; whole; part ] ->
      let+ text = floatText sign whole part in
      text ^ "f64"
  | "EFloat32", [ _; sign; whole; part ] ->
      let+ text = floatText sign whole part in
      "(" ^ text ^ "f32)"
  (* The value is the JSON number as .NET wrote it, at its scale: 1.10. *)
  | "EDecimal", [ _; value ] ->
      let+ text = numberText value in
      "(" ^ text ^ "dec)"
  | "EUnwrap", [ _; value ] ->
      let+ value = recurse value in
      "(" ^ value ^ ")?"
  | "EChar", [ _; value ] ->
      let+ text = stringValue value in
      charLiteral text
  | "EString", [ _; segments ] ->
      let segment element =
        let* name, fields = enumCase element in
        match (name, fields) with
        | "StringText", [ text ] ->
            let+ text = stringValue text in
            (* Strings render interpolated (`$"..."`), where a literal brace
               is written doubled. *)
            escapedStringContents text |> replace "{" "{{" |> replace "}" "}}"
        | "StringInterpolation", [ expr ] ->
            let choice =
              match enumCase expr with
              | Ok ("EApply", [ _; fn; _; _ ]) -> (
                  match enumCase fn with
                  | Ok ("EFnName", _ :: callee :: _) -> nameChoice callee
                  | _ -> None)
              | _ -> None
            in
            let* chosen = recordedChoice choice in
            let value = match chosen with None -> implicitDisplayArgument expr | Some _ -> expr in
            let+ text = recurse value in
            "{" ^ text ^ "}"
        | _ -> unsupportedFeature ("the string segment " ^ name)
      in
      let+ segments = ResultList.mapResults segment (arrayItems segments) in
      "$\"" ^ String.concat "" segments ^ "\""
  | "EVariable", [ _; name ] -> stringValue name
  | "EArg", [ _; index ] -> (
      match argumentIndex index with
      | Some index ->
          if index >= 0 && index < List.length parameters then
            Ok (List.nth parameters index)
          else Error ("Invalid package argument index " ^ string_of_int index)
      | None -> Error "Invalid package argument index")
  | "ESelf", [ _ ] -> Ok selfName
  | "EValue", [ _; name ] -> resolvedName name
  | "EFnName", [ _; name ] -> named name []
  | "EFnName", [ _; name; bounds ] -> named name (arrayItems bounds)
  | "EFnName", [ _; name; bounds; typeArgs ] ->
      let* name = named name (arrayItems bounds) in
      typedName name typeArgs
  | "EList", [ _; values ] ->
      let+ values = renderMany (arrayItems values) in
      "[" ^ String.concat ", " values ^ "]"
  | "ETuple", [ _; first; second; rest ] ->
      let+ values = renderMany (first :: second :: arrayItems rest) in
      "(" ^ String.concat ", " values ^ ")"
  | "EDict", [ _; entries ] ->
      let entry element =
        match arrayItems element with
        | [ key; value ] ->
            let* key = recurse key in
            let+ value = recurse value in
            key ^ ": " ^ value
        | _ -> Error "Invalid package dictionary entry"
      in
      let+ entries = ResultList.mapResults entry (arrayItems entries) in
      "Dict { " ^ String.concat ", " entries ^ " }"
  | "ELet", [ _; pattern; annotation; value; body ] ->
      let* pattern = renderLetPattern pattern in
      let* annotation =
        match annotation with
        | `Null -> Ok ""
        | annotation ->
            let+ typ = renderType annotation in
            ": " ^ typ
      in
      let* value = recurse value in
      let+ body = recurse body in
      "(let " ^ pattern ^ annotation ^ " = " ^ value ^ " in " ^ body ^ ")"
  | "EIf", _ ->
      (* An else-if chain is written as one, not as nested parentheses, so
         a long chain (Posix.__fromErrno's) stays within the parser's
         nesting limit. *)
      let rec chain element =
        match enumCase element with
        | Ok ("EIf", [ _; condition; yes; no ]) -> (
            let* condition = recurse condition in
            let* yes = recurse yes in
            match no with
            | `Null -> Ok ("if " ^ condition ^ " then " ^ yes)
            | value ->
                let+ no = chain value in
                "if " ^ condition ^ " then " ^ yes ^ " else " ^ no)
        | _ -> recurse element
      in
      let+ text = chain element in
      "(" ^ text ^ ")"
  | "EInfix", _ :: operator :: left :: right :: choice ->
      let* op, methodName = infix operator (List.nth_opt choice 0) in
      let* left = recurse left in
      let+ right = recurse right in
      (match methodName with
      | None -> "(" ^ left ^ " " ^ op ^ " " ^ right ^ ")"
      | Some name -> name ^ "(" ^ left ^ ", " ^ right ^ ")")
  | "EApply", [ _; fn; typeArgs; args ] ->
      let* name, fields = enumCase fn in
      let* callee =
        match (name, fields) with
        | "EFnName", [ _; name ] -> named name []
        | "EFnName", ([ _; name; bounds ] | [ _; name; bounds; _ ]) ->
            named name (arrayItems bounds)
        | _ -> Result.map (fun fn -> "(" ^ fn ^ ")") (recurse fn)
      in
      application callee typeArgs args
  | "ELambda", [ _; patterns; body ] ->
      let* patterns =
        ResultList.mapResults renderLetPattern (arrayItems patterns)
      in
      let+ body = recurse body in
      "(fun " ^ String.concat " " patterns ^ " -> " ^ body ^ ")"
  | "ERecord", [ _; name; typeArgs; values ] ->
      let* name = resolvedName name in
      let* types = ResultList.mapResults renderType (arrayItems typeArgs) in
      let field element =
        match arrayItems element with
        | [ name; value ] ->
            let* name = stringValue name in
            let+ value = recurse value in
            fieldName name ^ " = " ^ value
        | _ -> Error "Invalid package record field"
      in
      let+ fields = ResultList.mapResults field (arrayItems values) in
      let name =
        if types = [] then name else name ^ "<" ^ String.concat ", " types ^ ">"
      in
      name ^ " { " ^ String.concat ", " fields ^ " }"
  | "ERecordFieldAccess", [ _; record; field ] ->
      let* record = recurse record in
      let+ field = stringValue field in
      "(" ^ record ^ ")." ^ fieldName field
  | "ERecordUpdate", [ _; record; updates ] ->
      let update element =
        match arrayItems element with
        | [ name; value ] ->
            let* name = stringValue name in
            let+ value = recurse value in
            fieldName name ^ " = " ^ value
        | _ -> Error "Invalid package record update"
      in
      let* record = recurse record in
      let+ updates = ResultList.mapResults update (arrayItems updates) in
      "{ " ^ record ^ " with " ^ String.concat ", " updates ^ " }"
  | "EEnum", [ _; name; typeArgs; enumName; values ] ->
      let* name = resolvedName name in
      let* name = typedName name typeArgs in
      let* leaf = stringValue enumName in
      let+ values = renderMany (arrayItems values) in
      name ^ "." ^ leaf
      ^ if values = [] then "" else "(" ^ String.concat ", " values ^ ")"
  | "EMatch", [ _; argument; cases ] ->
      let case element =
        match
          ( tryField "pat" element,
            Option.value ~default:`Null (tryField "whenCondition" element),
            tryField "rhs" element )
        with
        | Some pattern, guard, Some body ->
            let* pattern = renderMatchPattern pattern in
            let* guard =
              match guard with
              | `Null -> Ok ""
              | condition ->
                  let+ condition = recurse condition in
                  " when " ^ condition
            in
            let+ body = recurse body in
            "| " ^ pattern ^ guard ^ " -> " ^ body
        | _ -> Error "Invalid package match case"
      in
      let* argument = recurse argument in
      let+ cases = ResultList.mapResults case (arrayItems cases) in
      "(match " ^ argument ^ " with " ^ String.concat " " cases ^ ")"
  (* `;` after a parenthesised let does not parse here; a discarded binding
     sequences the same way. *)
  | "EStatement", [ _; first; next ] ->
      let* first = recurse first in
      let+ next = recurse next in
      "(let _ = " ^ first ^ " in " ^ next ^ ")"
  | "EPipe", [ _; initial; parts ] ->
      let part element =
        let* name, fields = enumCase element in
        match (name, fields) with
        | "EPipeVariable", [ _; name; args ] ->
            let* name = stringValue name in
            let+ args = renderMany (arrayItems args) in
            name ^ if args = [] then "" else "(" ^ String.concat ", " args ^ ")"
        | "EPipeLambda", [ _; patterns; body ] ->
            let* patterns =
              ResultList.mapResults renderLetPattern (arrayItems patterns)
            in
            let+ body = recurse body in
            "fun " ^ String.concat " " patterns ^ " -> " ^ body
        | "EPipeInfix", _ :: operator :: argument :: choice ->
            let* op, methodName = infix operator (List.nth_opt choice 0) in
            let+ argument = recurse argument in
            (match methodName with
            | None -> "(" ^ op ^ ") (" ^ argument ^ ")"
            | Some name -> name ^ "(" ^ argument ^ ")")
        | "EPipeFnCall", _ :: name :: typeArgs :: args :: bounds ->
            let bounds = List.concat_map arrayItems bounds in
            let* name = named name bounds in
            if arrayItems args = [] then typedName name typeArgs
            else application name typeArgs args
        | "EPipeEnum", [ _; name; caseName; values ] ->
            let* name = resolvedName name in
            let* leaf = stringValue caseName in
            let+ values = renderMany (arrayItems values) in
            name ^ "." ^ leaf
            ^ if values = [] then "" else "(" ^ String.concat ", " values ^ ")"
        | _ -> unsupportedFeature ("the pipe part " ^ name)
      in
      let* initial = recurse initial in
      List.fold_left
        (fun piped element ->
          let* piped = piped in
          let+ part = part element in
          "(" ^ piped ^ " |> " ^ part ^ ")")
        (Ok initial) (arrayItems parts)
  | _ -> unreadExpression name fields

let renderExpr parameters selfName element =
  renderExprWithSaved
    (fun _ _ -> Ok None)
    (fun _ _ name -> Ok name)
    parameters selfName element

let parseLocatedEntity kind hash json =
  try
    let root = parse json in
    match (tryField "entity" root, tryField "location" root) with
    | Some _, Some location ->
        let+ location = locationName location in
        { kind; hash; location; json }
    | _ ->
        Error ("Package server returned an invalid located entity for " ^ hash)
  with ex ->
    Error
      ("Package server returned invalid JSON for " ^ hash ^ ": " ^ message ex)

let tryPackageHash element =
  match (tryField "name" element, tryField "location" element) with
  | Some name, Some (`Assoc _ as location) -> (
      let hash =
        match enumCase name with
        | Ok ("Package", [ hash ]) -> Some hash
        | Ok ("TraitMethod", [ method_ ]) -> tryField "trait_" method_
        | _ -> None
      in
      Option.bind hash (fun hash ->
          match (parseHashJson (Yojson.Raw.to_string hash), locationName location) with
          | Ok hash, Ok name -> Some (hash, name)
          | _ -> None))
  | _ -> None

let distinct values =
  let rec loop found = function
    | [] -> List.rev found
    | value :: rest ->
        if List.mem value found then loop found rest
        else loop (value :: found) rest
  in
  loop [] values

let dependencyRefs json =
  try
    let rec collect element =
      let own = Option.to_list (tryPackageHash element) in
      if Option.is_some (writtenBuiltin element) then []
      else match element with
      | `Assoc fields ->
          own @ List.concat_map (fun (_, value) -> collect value) fields
      | `List values -> own @ List.concat_map collect values
      | _ -> own
    in
    Ok (distinct (collect (parse json)))
  with ex -> Error ("Could not inspect package dependencies: " ^ message ex)

let recordedDependencies json =
  let rec collect element =
    if Option.is_some (writtenBuiltin element) then Ok []
    else
      match element with
      | `Assoc [ ("Chosen", _) ] ->
          Result.map Option.to_list (recordedTarget (Some element))
      | _ ->
          let children =
            match element with
            | `Assoc fields -> List.map snd fields
            | `List children -> children
            | _ -> []
          in
          Result.map List.concat (ResultList.mapResults collect children)
  in
  try Result.map distinct (collect (parse json))
  with ex -> Error ("Invalid saved trait choices: " ^ message ex)

let retainedFunctionDependencies ~retained json =
  let rec collect element =
    let reference =
      match element with
      | `Assoc [ ("EFnName", `List (_ :: name :: bounds :: _)) ]
      | `Assoc [ ("EPipeFnCall", `List [ _; name; _; _; bounds ]) ]
        when (retained || arrayItems bounds <> [])
             && Option.is_none (writtenBuiltin name) ->
          packageFunctionRef name
      | `Assoc [ ("EFnName", `List [ _; name ]) ]
      | `Assoc [ ("EPipeFnCall", `List [ _; name; _; _ ]) ]
        when retained && Option.is_none (writtenBuiltin name) ->
          packageFunctionRef name
      | _ -> Ok None
    in
    let* reference = reference in
    let children =
      match element with
      | `Assoc fields -> List.map snd fields
      | `List children -> children
      | _ -> []
    in
    let+ dependencies = ResultList.mapResults collect children in
    Option.to_list reference @ List.concat dependencies
  in
  try Result.map distinct (collect (parse json))
  with ex -> Error ("Invalid saved function references: " ^ message ex)

type boundChoice = {
  parameter : string;
  traitHash : string;
  method_ : string;
  choice : HostedTraitCalls.choice;
}

type profileEntry = {
  parameter : string;
  traitHash : string;
  method_ : string;
  traitName : string;
  target : HostedTraitCalls.target;
}

let boundChoice element =
  match
    ( tryField "param" element,
      tryField "trait_" element,
      tryField "method_" element )
  with
  | Some param, Some traitHash, Some method_ ->
      let* parameter = stringValue param in
      let* traitHash = parseHashJson (Yojson.Raw.to_string traitHash) in
      let* method_ = stringValue method_ in
      let+ choice = recordedChoice (tryField "choice" element) in
      Option.map
        (fun choice -> { parameter; traitHash; method_; choice })
        choice
  | _ -> Error "Invalid saved generic bound"

let boundTraits entity =
  match tryField "entity" (parse entity.json) with
  | None -> []
  | Some value ->
      let bounds =
        Option.fold ~none:[] ~some:arrayItems (tryField "bounds" value)
      in
      List.filter_map
        (fun bound ->
          let parameter =
            Option.bind (tryField "param" bound) (fun value ->
                Result.to_option (stringValue value))
          in
          let trait_ =
            Option.bind (tryField "trait_" bound) (tryField "trait_")
          in
          let resolved = Option.bind trait_ (tryField "resolved") in
          match (parameter, Option.map enumCase resolved) with
          | Some parameter, Some (Ok ("Ok", [ value ])) ->
              Option.map
                (fun (hash, name) -> ((parameter, hash), name))
                (tryPackageHash value)
          | _ -> None)
        bounds

let renderTraitRef value =
  match (tryField "trait_" value, tryField "typeArgs" value) with
  | Some trait_, Some args ->
      let* name = resolvedName trait_ in
      let+ args = ResultList.mapResults renderType (arrayItems args) in
      name ^ if args = [] then "" else "<" ^ String.concat ", " args ^ ">"
  | _ -> Error "Invalid package trait reference"

let renderTypeParameters types bounds =
  let* types = ResultList.mapResults stringValue (arrayItems types) in
  let* bounds =
    ResultList.mapResults
      (fun bound ->
        match (tryField "param" bound, tryField "trait_" bound) with
        | Some param, Some trait_ ->
            let* param = stringValue param in
            let+ trait_ = renderTraitRef trait_ in
            (param, trait_)
        | _ -> Error "Invalid package trait bound")
      (Option.fold ~none:[] ~some:arrayItems bounds)
  in
  if List.exists (fun (param, _) -> not (List.mem param types)) bounds then
    Error "Package bound refers to an undeclared type parameter"
  else
    Ok
      (if types = [] then ""
       else
         "<"
         ^ String.concat ", "
             (List.map
                (fun param ->
                  let constraints =
                    List.filter_map
                      (fun (name, trait_) ->
                        if name = param then Some trait_ else None)
                      bounds
                  in
                  "'" ^ param
                  ^
                  if constraints = [] then ""
                  else ": " ^ String.concat " + " constraints)
                types)
         ^ ">")

let renderParameters parameters =
  ResultList.mapResults
    (fun element ->
      match (tryField "name" element, tryField "typ" element) with
      | Some name, Some typ ->
          let* name = stringValue name in
          let name =
            NameSyntax.formatIdentifier (NameSyntax.identifierFromText name)
          in
          let+ typ = renderType typ in
          (name, "(" ^ name ^ ": " ^ typ ^ ")")
      | _ -> Error "Invalid package function parameter")
    (arrayItems parameters)

(* An older trait with a ceiling has a different identity. It cannot be
   represented by a current trait signature. *)
let checkTraitMethodVersion method_ =
  match tryField "permissionCeiling" method_ with
  | None | Some `Null -> Ok ()
  | Some _ -> unsupportedFeature "a historical trait method permission ceiling"

let renderEntityWithSaved saved reference entity =
  try
    let root = parse entity.json in
    match tryField "entity" root with
    | None -> Error ("Missing package entity " ^ entity.hash)
    | Some value -> (
        let parts = String.split_on_char '.' entity.location in
        match List.rev parts with
        | [] | [ _ ] -> Error ("Invalid package location " ^ entity.location)
        | leaf :: reversedModule -> (
            let moduleName = String.concat "." (List.rev reversedModule) in
            let prefix body =
              {
                name = "package:" ^ entity.location ^ "@" ^ entity.hash;
                source = "module " ^ moduleName ^ "\n" ^ body;
              }
            in
            match entity.kind with
            | PackageTrait -> (
                match
                  (tryField "typeParams" value, tryField "methods" value)
                with
                | Some types, Some methods ->
                    let* types =
                      renderTypeParameters types (tryField "bounds" value)
                    in
                    let* methods =
                      ResultList.mapResults
                        (fun method_ ->
                          match
                            ( tryField "name" method_,
                              tryField "typeParams" method_,
                              tryField "parameters" method_,
                              tryField "returnType" method_ )
                          with
                          | Some name, Some types, Some parameters, Some result
                            ->
                              let* name = stringValue name in
                              let* types =
                                renderTypeParameters types
                                  (tryField "bounds" method_)
                              in
                              let* parameters = renderParameters parameters in
                              let* () = checkTraitMethodVersion method_ in
                              let+ result = renderType result in
                              "  let " ^ name ^ types ^ " "
                              ^ String.concat " " (List.map snd parameters)
                              ^ " : " ^ result
                          | _ -> Error "Invalid package trait method")
                        (arrayItems methods)
                    in
                    Ok
                      (prefix
                         ("trait " ^ leaf ^ types ^ " =\n"
                        ^ String.concat "\n" methods))
                | _ -> Error ("Invalid package trait " ^ entity.location))
            | PackageImpl -> (
                match
                  ( tryField "trait_" value,
                    tryField "traitTypeArgs" value,
                    tryField "self" value,
                    tryField "typeParams" value,
                    tryField "methods" value )
                with
                | Some trait_, Some args, Some self, Some types, Some methods ->
                    let* trait_ = resolvedName trait_ in
                    let* args =
                      ResultList.mapResults renderType (arrayItems args)
                    in
                    let* self = renderType self in
                    let* types =
                      renderTypeParameters types (tryField "bounds" value)
                    in
                    let+ methods =
                      ResultList.mapResults
                        (fun method_ ->
                          match arrayItems method_ with
                          | [ name; target ] ->
                              let* name = stringValue name in
                              let+ target = resolvedName target in
                              "  let " ^ name ^ " = " ^ target
                          | _ -> Error "Invalid package implementation method")
                        (arrayItems methods)
                    in
                    prefix
                      ("impl" ^ types ^ " " ^ trait_
                      ^ (if args = [] then ""
                         else "<" ^ String.concat ", " args ^ ">")
                      ^ " for (" ^ self ^ ") =\n" ^ String.concat "\n" methods)
                | _ ->
                    Error ("Invalid package implementation " ^ entity.location))
            | PackageFunction -> (
                match
                  ( tryField "parameters" value,
                    tryField "typeParams" value,
                    tryField "returnType" value,
                    tryField "body" value )
                with
                | Some parameters, Some typeParams, Some returnType, Some body
                  ->
                    let parameter element =
                      match
                        (tryField "name" element, tryField "typ" element)
                      with
                      | Some name, Some typ ->
                          let* name = stringValue name in
                          let sourceName =
                            NameSyntax.formatIdentifier
                              (NameSyntax.identifierFromText name)
                          in
                          let+ typ = renderType typ in
                          (sourceName, "(" ^ sourceName ^ ": " ^ typ ^ ")")
                      | _ -> Error "Invalid package function parameter"
                    in
                    let* parameters =
                      ResultList.mapResults parameter (arrayItems parameters)
                    in
                    let* types =
                      renderTypeParameters typeParams (tryField "bounds" value)
                    in
                    let* result = renderType returnType in
                    let+ body =
                      renderExprWithSaved saved reference (List.map fst parameters) entity.location body
                    in
                    prefix
                      ("let " ^ leaf ^ types ^ " "
                      ^ String.concat " " (List.map snd parameters)
                      ^ " : " ^ result ^ " = " ^ body)
                | _ -> Error ("Invalid package function " ^ entity.location))
            | PackageValue -> (
                match tryField "body" value with
                | Some body ->
                    let+ body = renderExprWithSaved saved reference [] entity.location body in
                    prefix ("val " ^ leaf ^ " = " ^ body)
                | None -> Error ("Invalid package value " ^ entity.location))
            | PackageType -> (
                match tryField "declaration" value with
                | None -> Error ("Invalid package type " ^ entity.location)
                | Some declaration -> (
                    match
                      ( tryField "typeParams" declaration,
                        tryField "definition" declaration )
                    with
                    | Some typeParams, Some definition -> (
                        let* types =
                          renderTypeParameters typeParams
                            (tryField "bounds" declaration)
                        in
                        let* name, fields = enumCase definition in
                        let head = "type " ^ leaf ^ types ^ " = " in
                        match (name, fields) with
                        | "Alias", [ target ] ->
                            let+ typ = renderType target in
                            prefix (head ^ typ)
                        | "Record", [ fields ] ->
                            let field element =
                              match
                                (tryField "name" element, tryField "typ" element)
                              with
                              | Some name, Some typ ->
                                  let* name = stringValue name in
                                  let+ typ = renderType typ in
                                  fieldName name ^ ": " ^ typ
                              | _ -> Error "Invalid package record field"
                            in
                            let+ fields =
                              ResultList.mapResults field (arrayItems fields)
                            in
                            prefix
                              (head ^ "{ " ^ String.concat ", " fields ^ " }")
                        | "Enum", [ cases ] ->
                            let case element =
                              match
                                ( tryField "name" element,
                                  tryField "fields" element )
                              with
                              | Some name, Some fields ->
                                  let* name = stringValue name in
                                  let field element =
                                    match tryField "typ" element with
                                    | Some typ -> renderType typ
                                    | None -> Error "Invalid package enum field"
                                  in
                                  let+ fields =
                                    ResultList.mapResults field
                                      (arrayItems fields)
                                  in
                                  name
                                  ^
                                  if fields = [] then ""
                                  else " of " ^ String.concat " * " fields
                              | _ -> Error "Invalid package enum case"
                            in
                            let+ cases =
                              ResultList.mapResults case (arrayItems cases)
                            in
                            (* The leading bar keeps `type Overflow = | Overflow`
                               an enum; without it a case named like its type
                               reads as an alias of itself. *)
                            prefix (head ^ "| " ^ String.concat " | " cases)
                        | _ -> unsupportedFeature ("the type definition " ^ name)
                        )
                    | _ ->
                        Error
                          ("Invalid package type declaration " ^ entity.location)
                    ))))
  with ex ->
    Error ("Could not render package " ^ entity.location ^ ": " ^ message ex)

let renderEntity entity =
  renderEntityWithSaved (fun _ _ -> Ok None) (fun _ _ name -> Ok name) entity

let candidatePrefixes isKnownName names =
  names
  |> List.filter (fun name -> not (isKnownName name))
  |> List.concat_map (fun name ->
      let parts = String.split_on_char '.' name in
      List.init
        (max 0 (List.length parts - 1))
        (fun index ->
          String.concat "."
            (List.filteri (fun i _ -> i < List.length parts - index) parts)))
  |> distinct

(* Browsing descends this many module levels below a module it was asked
   about: enough for WrittenTypes.implMemberPath, which places an
   implementation at <module>[.<Type>].<Trait>, without walking a whole
   package tree for every name. *)
let browseDepth = 2

(* Where a written name's declaration can live: the name itself (a leaf, or
   a module) and its parent (the module of a function, or the type or trait
   of a case or method). Browsing a leaf, or a listing with nothing in it,
   continues at its parent, which is how a method's trait module is reached.
   Owners and other distant prefixes are never browsed for their own sake:
   their subtrees hold the whole package tree. *)
let nearbyModules isKnownName names =
  names
  |> List.filter (fun name -> not (isKnownName name))
  |> List.concat_map (fun name ->
      let parts = String.split_on_char '.' name in
      let count = List.length parts in
      List.filter_map
        (fun drop ->
          if count - drop < 1 then None
          else Some (String.concat "." (List.take (count - drop) parts), 0))
        [ 0; 1 ])
  |> List.filter (fun (name, _) -> not (isKnownName name))
  |> distinct

let escapeDataString text =
  let escaped = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      match c with
      | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '~' ->
          Buffer.add_char escaped c
      | _ -> Buffer.add_string escaped (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents escaped

(* The upstream /:location module browser returns complete LocatedItems and
   direct child modules, including traits and impls. Keep non-trait items in
   the hash index for dependency loading, without importing unrelated bodies. *)
let parseModuleInventory moduleName json =
  try
    let root = parse json in
    match tryField "submodules" root with
    | None -> Ok None
    | Some modules ->
        let* modules =
          ResultList.mapResults
            (fun parts ->
              let* parts =
                ResultList.mapResults stringValue (arrayItems parts)
              in
              let name = String.concat "." parts in
              (* The interpreter resolves `Stdlib.X` inside its own owner, so
                 the children of a module asked for without the owner come
                 back owner-qualified: `Darklang.Stdlib.X.Tests`. *)
              let ownerQualified =
                match parts with
                | _owner :: rest ->
                    String.starts_with ~prefix:(moduleName ^ ".")
                      (String.concat "." rest)
                | [] -> false
              in
              if
                String.starts_with ~prefix:(moduleName ^ ".") name
                || ownerQualified
              then Ok name
              else Error ("Invalid package child module '" ^ name ^ "'"))
            (arrayItems modules)
        in
        let* entities =
          ResultList.collectResults
            (fun (field, kind) ->
              ResultList.mapResults
                (fun item ->
                  match
                    Option.bind (tryField "entity" item) (tryField "hash")
                  with
                  | None -> Error "Package inventory item is missing its hash"
                  | Some hash ->
                      let* hash = parseHashJson (Yojson.Raw.to_string hash) in
                      parseLocatedEntity kind hash (Yojson.Raw.to_string item))
                (Option.fold ~none:[] ~some:arrayItems (tryField field root)))
            [
              ("types", PackageType);
              ("values", PackageValue);
              ("fns", PackageFunction);
              ("traits", PackageTrait);
              ("impls", PackageImpl);
            ]
        in
        Ok (Some (entities, modules))
  with ex -> Error ("Invalid package module inventory: " ^ message ex)

(* A browser leaf may shadow a module. Trait/impl leaves still carry their
   complete body; the route itself supplies the canonical location. *)
let parseBrowserTraitLeaf location json =
  try
    let root = parse json in
    let kind =
      if
        Option.is_some (tryField "trait_" root)
        && Option.is_some (tryField "self" root)
      then Some PackageImpl
      else if Option.is_some (tryField "methods" root) then Some PackageTrait
      else None
    in
    match kind with
    | None -> Ok []
    | Some kind ->
        let* hash =
          match tryField "hash" root with
          | None -> Error "Package browser trait item is missing its hash"
          | Some hash -> parseHashJson (Yojson.Raw.to_string hash)
        in
        let parts = String.split_on_char '.' location in
        let owner = List.hd parts in
        let name = List.hd (List.rev parts) in
        let modules = List.tl parts |> List.rev |> List.tl |> List.rev in
        let located =
          Yojson.Safe.to_string
            (`Assoc
               [
                 ("owner", `String owner);
                 ("modules", `List (List.map (fun name -> `String name) modules));
                 ("name", `String name);
               ])
        in
        let+ entity =
          parseLocatedEntity kind hash
            ("{\"entity\":" ^ json ^ ",\"location\":" ^ located ^ "}")
        in
        [ entity ]
  with ex -> Error ("Invalid package browser trait item: " ^ message ex)

(* The module that holds an item: its location without the leaf. *)
let packageModule location =
  let parts = String.split_on_char '.' location in
  String.concat "." (List.take (max 1 (List.length parts - 1)) parts)

let resolveNames config resolutionEnv knownTraits packageLocations names =
  (* NameResolution reads `Stdlib.X` as `Darklang.Stdlib.X`, as the
     interpreter does; look the owner-qualified name up too, so a Stdlib item
     the compiler does not embed is fetched under its package location. *)
  let names =
    distinct
      (names
      @ List.filter_map
          (fun name ->
            if String.starts_with ~prefix:"Stdlib." name then
              Some ("Darklang." ^ name)
            else None)
          names)
  in
  let client = PackageIO.create () in
  Fun.protect
    ~finally:(fun () -> PackageIO.dispose client)
    (fun () ->
      let isKnownName name =
        StringOrder.Set.mem name packageLocations
        || List.exists
             (fun context ->
               Result.is_ok (NameResolution.resolve context name resolutionEnv))
             [
               NameResolution.Type;
               NameResolution.Callable;
               NameResolution.Value;
             ]
      in
      let discoverable entity =
        (entity.kind = PackageTrait || entity.kind = PackageImpl)
        && not (isKnownName entity.location)
      in
      let fetchLocated kind hash =
        let path =
          "/" ^ kindPath kind ^ "/get/with-location/" ^ escapeDataString hash
        in
        let* result = fetchByHash client config path in
        match result with
        | Missing -> Ok None
        | Found json ->
            let+ entity = parseLocatedEntity kind hash json in
            Some entity
      in
      let shadowedModules = ref StringOrder.Set.empty in
      let rec browse modules visited inventory =
        let below depth names =
          if depth >= browseDepth then []
          else List.map (fun name -> (name, depth + 1)) names
        in
        match modules with
        | [] ->
            (* WrittenTypes.implMemberPath fixes impl locations as
               <module>[.<Type>].<Trait>. Alias-only impls have no child
               method module, so search's module list cannot reveal them. *)
            let traitNames =
              StringOrder.Map.bindings inventory
              |> List.filter_map (fun (_, entity) ->
                  if entity.kind = PackageTrait then Some entity.location
                  else None)
            in
            let probes =
              StringOrder.Set.elements !shadowedModules
              |> List.concat_map (fun location ->
                  List.map
                    (fun trait ->
                      let leaf =
                        List.hd (List.rev (String.split_on_char '.' trait))
                      in
                      location ^ "." ^ leaf)
                    (traitNames @ knownTraits))
              |> distinct
              |> List.filter (fun name ->
                  not (StringOrder.Set.mem name visited))
            in
            if probes = [] then Ok (visited, inventory)
            else
              browse (List.map (fun name -> (name, 0)) probes) visited inventory
        | (name, _) :: rest when StringOrder.Set.mem name visited ->
            browse rest visited inventory
        | (name, depth) :: rest -> (
            let visited = StringOrder.Set.add name visited in
            match findByName client config ("/" ^ escapeDataString name) with
            | Error _ | Ok Missing -> browse rest visited inventory
            | Ok (Found json) ->
                let* parsed = parseModuleInventory name json in
                let* entities, children =
                  match parsed with
                  | Some ([], []) ->
                      (* An empty listing names no module: what the name means
                         lives in its parent, as for a leaf. *)
                      let parent =
                        String.split_on_char '.' name
                        |> List.rev |> List.tl |> List.rev |> String.concat "."
                      in
                      Ok ([], if parent = "" then [] else [ (parent, depth) ])
                  | Some (entities, children) ->
                      Ok (entities, below depth children)
                  | None ->
                      let* entities = parseBrowserTraitLeaf name json in
                      if entities = [] then
                        shadowedModules :=
                          StringOrder.Set.add name !shadowedModules;
                      let path =
                        "/search?modules=" ^ escapeDataString name
                        ^ "&searchDepth=direct&entityTypes=module"
                      in
                      let* children =
                        match findByName client config path with
                        | Error _ | Ok Missing -> Ok []
                        | Ok (Found json) -> (
                            let+ inventory = parseModuleInventory name json in
                            match inventory with
                            | None -> []
                            | Some (_, children) -> children)
                      in
                      let parent =
                        String.split_on_char '.' name
                        |> List.rev |> List.tl |> List.rev |> String.concat "."
                      in
                      (* A leaf's siblings sit at the leaf's own depth. *)
                      Ok
                        ( entities,
                          below depth children
                          @ if parent = "" then [] else [ (parent, depth) ] )
                in
                let* inventory =
                  List.fold_left
                    (fun result entity ->
                      let* inventory = result in
                      match StringOrder.Map.find_opt entity.hash inventory with
                      | Some previous when previous.kind <> entity.kind ->
                          Error
                            ("Package hash has conflicting item kinds: "
                           ^ entity.hash)
                      | Some _ -> Ok inventory
                      | None ->
                          Ok (StringOrder.Map.add entity.hash entity inventory))
                    (Ok inventory) entities
                in
                browse (children @ rest) visited inventory)
      in
      let findRoots () =
        let attempts =
          List.concat_map
            (fun name ->
              List.map
                (fun kind ->
                  let path =
                    "/" ^ kindPath kind ^ "/find/" ^ escapeDataString name
                  in
                  let* result = findByName client config path in
                  match result with
                  | Missing -> Ok []
                  | Found json ->
                      let+ hash = parseHashJson json in
                      [ (kind, hash, name) ])
                allKinds)
            (List.filter
               (fun name -> not (isKnownName name))
               (candidatePrefixes isKnownName names))
        in
        let roots =
          List.concat_map
            (function Ok values -> values | Error _ -> [])
            attempts
        in
        if roots <> [] || List.for_all Result.is_ok attempts then
          Ok (distinct roots)
        else
          match List.find_opt Result.is_error attempts with
          | Some (Error error) -> Error error
          | _ -> Ok []
      in
      let rec load pending visited queued browsed inventory loaded saved =
        match pending with
        | [] -> Ok (List.rev loaded, saved)
        | (_, hash, _, caller) :: rest
          when (match caller with
                | None -> StringOrder.Set.mem hash visited
                | Some _ -> StringOrder.Map.mem hash saved) ->
            load rest visited queued browsed inventory loaded saved
        | (kind, hash, name, caller) :: rest -> (
            let* browsed, inventory =
              match name, caller with
              | Some name, None when not (StringOrder.Map.mem hash inventory) ->
                  browse [ (packageModule name, 0) ] browsed inventory
              | _ -> Ok (browsed, inventory)
            in
            let* entity =
              match caller, StringOrder.Map.find_opt hash inventory with
              | Some _, _ -> fetchLocated PackageFunction hash
              | None, Some entity -> Ok (Some entity)
              | None, None -> (
                  match kind with
                  | Some kind -> fetchLocated kind hash
                  | None ->
                      (* Each kind is asked in turn until one has the hash;
                         against the interpreter every miss costs a request. *)
                      Ok
                        (List.find_map
                           (fun kind ->
                             match fetchLocated kind hash with
                             | Ok (Some entity) -> Some entity
                             | _ -> None)
                           [
                             PackageFunction;
                             PackageType;
                             PackageValue;
                             PackageImpl;
                             PackageTrait;
                           ]))
            in
            match entity with
            | None -> (
                match caller with
                | None -> Error ("Package dependency " ^ hash ^ " was not found")
                | Some caller ->
                    Error (caller ^ ": saved trait method " ^ hash ^ " was not found"))
            | Some entity ->
                let* () =
                  match caller with
                  | None -> Ok ()
                  | Some caller ->
                      let reported =
                        Option.bind (tryField "entity" (parse entity.json)) (tryField "hash")
                      in
                      match Option.map (fun value -> parseHashJson (Yojson.Raw.to_string value)) reported with
                      | Some (Ok reported) when reported = hash -> Ok ()
                      | _ -> Error (caller ^ ": server returned a different function for saved trait method " ^ hash)
                in
                let* dependencies = dependencyRefs entity.json in
                let* targets = recordedDependencies entity.json in
                let* functionDependencies =
                  retainedFunctionDependencies ~retained:(Option.is_some caller)
                    entity.json
                in
                let retainedHashes =
                  List.fold_left
                    (fun hashes (target : HostedTraitCalls.target) ->
                      StringOrder.Set.add target.HostedTraitCalls.hash hashes)
                    StringOrder.Set.empty functionDependencies
                in
                let savedRequests =
                  List.map
                    (fun (target : HostedTraitCalls.target) ->
                      (Some PackageFunction, target.HostedTraitCalls.hash, target.HostedTraitCalls.location,
                       Some (entity.location ^ "@" ^ entity.hash)))
                    (targets @ functionDependencies)
                in
                let next =
                  List.filter_map
                    (fun (hash, name) ->
                      (* A name the compiler defines is left to it, `__`
                         helpers included: one only darkc declares is then
                         a compile error in the hosted code, not a silent
                         stand-in. *)
                      if isKnownName name || StringOrder.Set.mem hash retainedHashes
                      then None
                      else Some (None, hash, Some name, None))
                    dependencies
                in
                (* A trait or impl already pending stays where it is. *)
                let discovered =
                  StringOrder.Map.bindings inventory
                  |> List.filter_map (fun (hash, entity) ->
                      if
                        discoverable entity
                        && (not (StringOrder.Set.mem hash visited))
                        && not (StringOrder.Set.mem hash queued)
                      then Some (Some entity.kind, hash, Some entity.location, None)
                      else None)
                in
                let queued =
                  List.fold_left
                    (fun queued (_, hash, _, _) -> StringOrder.Set.add hash queued)
                    queued discovered
                in
                let visited, loaded, saved =
                  match caller with
                  | None -> (StringOrder.Set.add hash visited, entity :: loaded, saved)
                  | Some _ -> (visited, loaded, StringOrder.Map.add hash entity saved)
                in
                load (savedRequests @ next @ rest @ discovered)
                  visited queued browsed inventory loaded saved)
      in
      let candidates =
        candidatePrefixes isKnownName names
        |> List.filter (fun name -> not (isKnownName name))
      in
      let* browsed, inventory =
        browse
          (nearbyModules isKnownName names)
          StringOrder.Set.empty StringOrder.Map.empty
      in
      let* namedRoots = findRoots () in
      let roots = List.map (fun (kind, hash, _) -> (kind, hash)) namedRoots in
      let inventoryRoots =
        StringOrder.Map.bindings inventory
        |> List.filter_map (fun (hash, entity) ->
            if List.mem entity.location candidates then Some (entity.kind, hash)
            else None)
      in
      let roots = distinct (roots @ inventoryRoots) in
      let* rootEntities =
        ResultList.mapResults
          (fun (kind, hash) ->
            let* entity =
              match StringOrder.Map.find_opt hash inventory with
              | Some entity -> Ok (Some entity)
              | None -> fetchLocated kind hash
            in
            match entity with
            | Some entity -> Ok entity
            | None -> Error ("Package root was not found: " ^ hash))
          roots
      in
      let modules =
        List.map (fun entity -> packageModule entity.location) rootEntities
        |> distinct
      in
      let* browsed, inventory =
        browse (List.map (fun name -> (name, 0)) modules) browsed inventory
      in
      let inventory =
        List.fold_left
          (fun inventory entity ->
            StringOrder.Map.add entity.hash entity inventory)
          inventory rootEntities
      in
      let discovered =
        StringOrder.Map.bindings inventory
        |> List.filter_map (fun (hash, entity) ->
            if discoverable entity then
              Some (Some entity.kind, hash, Some entity.location, None)
            else None)
      in
      let* entities, saved =
        load
          (List.map
             (fun entity ->
               (Some entity.kind, entity.hash, Some entity.location, None))
             rootEntities
          @ discovered)
          StringOrder.Set.empty StringOrder.Set.empty browsed inventory []
          StringOrder.Map.empty
      in
      (* Trait implementations are loaded by discovery, beside whatever the
         roots need; one of them over a type this compiler lacks (an impl for
         Decimal, say) must not fail a program that never uses it. What the
         roots reach by reference still fails with its reason. *)
      let byHash =
        List.fold_left
          (fun map entity -> StringOrder.Map.add entity.hash entity map)
          StringOrder.Map.empty entities
      in
      let rec reach seen = function
        | [] -> seen
        | hash :: rest when StringOrder.Set.mem hash seen -> reach seen rest
        | hash :: rest -> (
            let seen = StringOrder.Set.add hash seen in
            match StringOrder.Map.find_opt hash byHash with
            | None -> reach seen rest
            | Some entity ->
                let next =
                  match dependencyRefs entity.json with
                  | Ok refs -> List.map fst refs
                  | Error _ -> []
                in
                reach seen (next @ rest))
      in
      let needed =
        let roots = List.map (fun entity -> entity.hash) rootEntities in
        let savedDependencies =
          StringOrder.Map.bindings saved
          |> List.concat_map (fun (_, entity) ->
              match dependencyRefs entity.json with
              | Ok refs -> List.map fst refs
              | Error _ -> [])
        in
        reach StringOrder.Set.empty (roots @ savedDependencies)
      in
      let methods = ref [] and methodCount = ref 0 in
      let instances = ref StringOrder.Map.empty and pendingInstances = ref [] in
      let savedBounds = ref [] in
      let savedName caller hash =
        match StringOrder.Map.find_opt hash saved with
        | None -> Error (caller ^ ": missing saved function " ^ hash)
        | Some entity -> Ok (HostedTraitCalls.targetName entity.location hash)
      in
      let newMethod caller methodName (target : HostedTraitCalls.target) =
        let+ targetName = savedName caller target.HostedTraitCalls.hash in
        let marker = HostedTraitCalls.marker !methodCount in
        incr methodCount;
        { HostedTraitCalls.marker; methodName; target; targetName; caller }
      in
      let genericInstance caller entity profile =
        let key (entry : profileEntry) =
          ( entry.parameter,
            entry.traitHash,
            entry.method_,
            entry.target.HostedTraitCalls.hash )
        in
        let profile =
          List.sort_uniq
            (fun left right -> Stdlib.compare (key left) (key right))
            profile
        in
        let parts =
          List.map
            (fun (entry : profileEntry) ->
              `List
                (List.map
                   (fun text -> `String text)
                   [
                     entry.parameter;
                     entry.traitHash;
                     entry.method_;
                     entry.target.HostedTraitCalls.hash;
                   ]))
            profile
        in
        let identity =
          Yojson.Safe.to_string (`List (`String entity.hash :: parts))
        in
        let instance = HostedTraitCalls.instanceName entity.location identity in
        match StringOrder.Map.find_opt instance !instances with
        | Some existing when existing = identity -> Ok instance
        | Some _ ->
            Error (caller ^ ": saved trait specialization identity collision")
        | None ->
            let* bindings =
              ResultList.mapResults
                (fun (entry : profileEntry) ->
                  let+ methodCall =
                    newMethod caller
                      (entry.traitName ^ "." ^ entry.method_)
                      entry.target
                  in
                  {
                    HostedTraitCalls.parameter = entry.parameter;
                    traitName = entry.traitName;
                    methodCall;
                  })
                profile
            in
            instances := StringOrder.Map.add instance identity !instances;
            savedBounds :=
              { HostedTraitCalls.instance; bindings } :: !savedBounds;
            pendingInstances :=
              ({ entity with location = instance }, profile)
              :: !pendingInstances;
            Ok instance
      in
      let render ?(retained = false) ?(profile = []) entity =
        let methodSnapshot, countSnapshot = (!methods, !methodCount) in
        let instancesSnapshot, pendingSnapshot =
          (!instances, !pendingInstances)
        in
        let boundsSnapshot = !savedBounds in
        let caller = entity.location ^ "@" ^ entity.hash in
        let choose methodName = function
          | HostedTraitCalls.Chosen target -> Some target
          | HostedTraitCalls.FromTypeParam param ->
              List.find_map
                (fun (entry : profileEntry) ->
                  if
                    entry.parameter = param
                    && entry.traitName ^ "." ^ entry.method_ = methodName
                  then Some entry.target
                  else None)
                profile
        in
        let mark methodName choice =
          match choose methodName choice with
          | None -> Ok None
          | Some target ->
              let+ methodCall = newMethod caller methodName target in
              methods := methodCall :: !methods;
              Some methodCall.HostedTraitCalls.marker
        in
        let reference reference bounds name =
          if
            ((not retained) && bounds = [])
            || Option.is_some (writtenBuiltin reference)
          then Ok name
          else
            let* target = packageFunctionRef reference in
            match target with
            | None -> Ok name
            | Some target when bounds = [] ->
                savedName caller target.HostedTraitCalls.hash
            | Some target -> (
                let hash = target.HostedTraitCalls.hash in
                match StringOrder.Map.find_opt hash saved with
                | None ->
                    Error (caller ^ ": missing saved generic function " ^ hash)
                | Some callee -> (
                    let* choices = ResultList.mapResults boundChoice bounds in
                    let traits = boundTraits callee in
                    let* evidence =
                      choices |> List.filter_map Fun.id
                      |> ResultList.mapResults (fun (choice : boundChoice) ->
                          let target =
                            match choice.choice with
                            | HostedTraitCalls.Chosen target -> Some target
                            | HostedTraitCalls.FromTypeParam outer ->
                                List.find_map
                                  (fun (entry : profileEntry) ->
                                    if
                                      entry.parameter = outer
                                      && entry.traitHash = choice.traitHash
                                      && entry.method_ = choice.method_
                                    then Some entry.target
                                    else None)
                                  profile
                          in
                          match target with
                          | None -> Ok None
                          | Some target -> (
                              match
                                List.assoc_opt
                                  (choice.parameter, choice.traitHash)
                                  traits
                              with
                              | None ->
                                  Error
                                    (caller
                                   ^ ": saved trait choice does not match a \
                                      bound of " ^ name)
                              | Some traitName ->
                                  Ok
                                    (Some
                                       {
                                         parameter = choice.parameter;
                                         traitHash = choice.traitHash;
                                         method_ = choice.method_;
                                         traitName;
                                         target;
                                       })))
                    in
                    match List.filter_map Fun.id evidence with
                    | [] -> savedName caller hash
                    | evidence -> genericInstance caller callee evidence))
        in
        match renderEntityWithSaved mark reference entity with
        | Ok _ as result -> result
        | Error _ as result ->
            methods := methodSnapshot;
            methodCount := countSnapshot;
            instances := instancesSnapshot;
            pendingInstances := pendingSnapshot;
            savedBounds := boundsSnapshot;
            result
      in
      let* rendered =
        ResultList.mapResults
          (fun entity ->
            match render entity with
            | Ok source -> Ok (Some source)
            | Error _ when not (StringOrder.Set.mem entity.hash needed) ->
                Ok None
            | Error message -> Error message)
          entities
      in
      let* savedSources =
        ResultList.mapResults
          (fun (hash, entity) ->
            let location = HostedTraitCalls.targetName entity.location hash in
            render ~retained:true { entity with location })
          (StringOrder.Map.bindings saved)
      in
      (* Equal type declarations share a hash, so one hash can have several
         names: ProgramTypes.TypeDeclaration.RecordField and
         ProgramTypes.PackageFn.Parameter are one record. The entity arrives
         under one of them; every other name the code uses is declared as an
         alias of it. Equal fns share a hash too, and one is written again
         under each other name, a root's name included. Equal vals do as well,
         and each other name is a val that reads the one that arrived. *)
      let declared =
        List.fold_left
          (fun names entity -> StringOrder.Set.add entity.location names)
          StringOrder.Set.empty entities
      in
      let aliases =
        List.concat_map
          (fun entity ->
            match dependencyRefs entity.json with
            | Ok refs -> refs
            | Error _ -> [])
          entities
        @ List.map (fun (_, hash, name) -> (hash, name)) namedRoots
        |> List.filter_map (fun (hash, name) ->
            match StringOrder.Map.find_opt hash byHash with
            | Some target
              when (target.kind = PackageType
                   || target.kind = PackageFunction
                   || target.kind = PackageValue)
                   && (not (StringOrder.Set.mem name declared))
                   && (not (isKnownName name))
                   && List.length (String.split_on_char '.' name) > 1 ->
                Some (name, target)
            | _ -> None)
        |> List.sort_uniq (fun (a, _) (b, _) -> String.compare a b)
      in
      let* aliasSources =
        ResultList.mapResults
          (fun (name, target) ->
            let parts = String.split_on_char '.' name in
            let leaf = List.hd (List.rev parts) in
            let moduleName =
              String.concat "." (List.rev (List.tl (List.rev parts)))
            in
            if target.kind = PackageFunction then
              render { target with location = name }
            else if target.kind = PackageValue then
              Ok
                {
                  name = "package:" ^ name ^ "@" ^ target.hash;
                  source =
                    "module " ^ moduleName ^ "\nval " ^ leaf ^ " = "
                    ^ target.location;
                }
            else
              let* types =
                match
                  Option.bind
                    (tryField "entity" (parse target.json))
                    (fun value -> tryField "declaration" value)
                with
                | Some declaration -> (
                    match tryField "typeParams" declaration with
                    | Some params -> renderTypeParameters params None
                    | None -> Ok "")
                | None -> Ok ""
              in
              Ok
                {
                  name = "package:" ^ name ^ "@" ^ target.hash;
                  source =
                    "module " ^ moduleName ^ "\ntype " ^ leaf ^ types ^ " = "
                    ^ target.location ^ types;
                })
          aliases
      in
      let rec renderInstances sources =
        match !pendingInstances with
        | [] -> Ok (List.rev sources)
        | (entity, profile) :: rest ->
            pendingInstances := rest;
            let* source = render ~retained:true ~profile entity in
            renderInstances (source :: sources)
      in
      let* instances = renderInstances [] in
      Ok
        ( List.filter_map Fun.id rendered
          @ aliasSources @ savedSources @ instances,
          List.rev !methods,
          List.rev !savedBounds ))

let resolveWritten ~knownTraits ~packageLocations config resolutionEnv units =
  let* names = WrittenSource.qualifiedNames units in
  resolveNames config resolutionEnv knownTraits packageLocations names

let withClient f =
  let client = PackageIO.create () in
  Fun.protect ~finally:(fun () -> PackageIO.dispose client) (fun () -> f client)

let locatedByHash client config kind hash =
  let path =
    "/" ^ kindPath kind ^ "/get/with-location/" ^ escapeDataString hash
  in
  let* result = fetchByHash client config path in
  match result with
  | Missing -> Ok None
  | Found json -> Result.map Option.some (parseLocatedEntity kind hash json)

(* The fn [hash] names, as an executable's entry calls it, with its
   parameter and return types as written. *)
let entryFunction config hash =
  withClient (fun client ->
      let* entity = locatedByHash client config PackageFunction hash in
      match entity with
      | None -> Ok None
      | Some entity -> (
          try
            match tryField "entity" (parse entity.json) with
            | None -> Error ("Package server returned no fn for " ^ hash)
            | Some fn ->
                let parameterType parameter =
                  match tryField "typ" parameter with
                  | Some typ -> renderType typ
                  | None -> Error ("Invalid fn parameter for " ^ hash)
                in
                let* parameters =
                  ResultList.mapResults parameterType
                    (Option.fold ~none:[] ~some:arrayItems
                       (tryField "parameters" fn))
                in
                let* returnType =
                  match tryField "returnType" fn with
                  | Some typ -> renderType typ
                  | None -> Error ("Invalid fn return type for " ^ hash)
                in
                Ok (Some (entity.location, parameters, returnType))
          with ex -> Error ("Invalid package fn " ^ hash ^ ": " ^ message ex)))

type root = Hash of string | Name of string

(* Spelled as the checker spells an item, with `Stdlib.` under its owner. *)
let canonicalName name =
  if String.starts_with ~prefix:"Stdlib." name then "Darklang." ^ name else name

(* The items from [root] to [target], with their hashes, following package
   references breadth first. Like resolution, it skips what the compiler defines itself, so it
   reads only answers the compile already fetched. *)
let callPath config resolutionEnv root target =
  let known name =
    List.exists
      (fun context ->
        Result.is_ok (NameResolution.resolve context name resolutionEnv))
      [ NameResolution.Type; NameResolution.Callable; NameResolution.Value ]
  in
  let target = canonicalName target in
  withClient (fun client ->
      let located hash =
        List.find_map
          (fun kind ->
            match locatedByHash client config kind hash with
            | Ok entity -> entity
            | Error _ -> None)
          [
            PackageFunction;
            PackageValue;
            PackageType;
            PackageImpl;
            PackageTrait;
          ]
      in
      let rootHash =
        match root with
        | Hash hash -> Some hash
        | Name name ->
            List.find_map
              (fun (kind, name) ->
                match
                  findByName client config
                    ("/" ^ kindPath kind ^ "/find/" ^ escapeDataString name)
                with
                | Ok (Found json) -> Result.to_option (parseHashJson json)
                | _ -> None)
              (List.concat_map
                 (fun kind -> [ (kind, name); (kind, canonicalName name) ])
                 [ PackageFunction; PackageValue ])
      in
      let rec walk budget visited = function
        | [] -> None
        | _ when budget = 0 -> None
        | (hash, _) :: rest when StringOrder.Set.mem hash visited ->
            walk budget visited rest
        | (hash, reversed) :: rest -> (
            let visited = StringOrder.Set.add hash visited in
            match located hash with
            | None -> walk (budget - 1) visited rest
            | Some entity ->
                let reversed = (entity.location, hash) :: reversed in
                if canonicalName entity.location = target then
                  Some (List.rev reversed)
                else
                  let next =
                    match dependencyRefs entity.json with
                    | Ok refs ->
                        List.filter_map
                          (fun (hash, name) ->
                            if known name then None else Some (hash, reversed))
                          refs
                    | Error _ -> []
                  in
                  walk (budget - 1) visited (rest @ next))
      in
      Option.bind rootHash (fun hash ->
          walk 2000 StringOrder.Set.empty [ (hash, []) ]))
