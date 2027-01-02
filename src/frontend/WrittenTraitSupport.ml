(* WrittenTraitSupport.ml - Frontend trait identities, concrete validation and static selection. *)
[@@@warning "-4"]

open WrittenTypeSupport
module WT = WrittenTypes
module WS = WrittenSource
module C = CheckedAST
module M = StringOrder.Map
module S = StringOrder.Set

let bind = Result.bind
let map = Result.map

let resolveTrait (globals : globals) path name =
  List.find_map
    (fun candidate ->
      Option.map
        (fun (signature : traitSignature) -> (signature.identity, signature))
        (M.find_opt candidate globals.traits))
    (NameResolution.candidateSpellings NameResolution.Type path name)

(* Fold every item, naming each failure and going on without it, so one pass
   names every item that fails. *)
let foldNamed name step init items =
  let result, errors =
    List.fold_left
      (fun (result, errors) item ->
        match step result item with
        | Ok result -> (result, errors)
        | Error error ->
            let error =
              match name item with
              | Some name -> name ^ ": " ^ error
              | None -> error
            in
            (result, error :: errors))
      (init, []) items
  in
  match errors with
  | [] -> Ok result
  | _ -> Error (String.concat "\n" (List.rev errors))

let itemName = function
  | WS.Function (path, fn) ->
      Some (String.concat "." (path @ [ fn.WT.name.WT.name ]))
  | WS.Trait (path, declaration) ->
      Some (String.concat "." (path @ [ declaration.WT.name.WT.name ]))
  | WS.Value _ | WS.Type _ | WS.Impl _ | WS.Expression _ -> None

let parameterTypes convert parameters =
  ResultList.traverse
    (function
      | WT.FPUnit _ -> Ok AST.TUnit
      | WT.FPNormal (_, _, typ, _, _, _, _) -> convert typ)
    parameters

let predeclare internalAccess types (base : globals) items symbols =
  foldNamed itemName
    (fun (globals, symbols) item ->
      match item with
      | WS.Trait (path, declaration) ->
          let name =
            String.concat "." (path @ [ declaration.WT.name.WT.name ])
          in
          if M.mem name globals.traits then
            Error ("Duplicate trait '" ^ name ^ "'")
          else
            let traitParams = List.map fst declaration.WT.typeParams in
            if List.length traitParams <> S.cardinal (S.of_list traitParams)
            then Error ("Duplicate type parameter in trait '" ^ name ^ "'")
            else
              bind
                (List.fold_left
                   (fun result (method_ : WT.traitMethodDecl) ->
                     bind result (fun (methods, symbols) ->
                         let methodName = method_.WT.name.WT.name in
                         if M.mem methodName methods then
                           Error ("Duplicate trait method '" ^ methodName ^ "'")
                         else
                           let typeParams =
                             traitParams @ List.map fst method_.WT.typeParams
                           in
                           if
                             List.length typeParams
                             <> S.cardinal (S.of_list typeParams)
                           then
                             Error
                               ("Duplicate type parameter in trait method '"
                              ^ methodName ^ "'")
                           else
                             let convert =
                               resolveWrittenType internalAccess types path
                                 (S.of_list typeParams)
                             in
                             bind (parameterTypes convert method_.WT.parameters)
                               (fun parameters ->
                                 map
                                   (fun return ->
                                     let id, symbols =
                                       C.internFunction
                                         (name ^ "." ^ methodName)
                                         symbols
                                     in
                                     ( M.add methodName
                                         {
                                           id;
                                           traitMethod = Some (name, methodName);
                                           bounds = [];
                                           typeParams;
                                           allowsExplicitTypeArgs = true;
                                           parameters;
                                           parameterNames = [];
                                           parameterAnnotations = None;
                                           return;
                                         }
                                         methods,
                                       symbols ))
                                   (convert method_.WT.returnType))))
                   (Ok (M.empty, symbols))
                   declaration.WT.methods)
                (fun (methods, symbols) ->
                  Ok
                    ( {
                        globals with
                        traits =
                          M.add name
                            {
                              identity = name;
                              methodOrder =
                                List.map
                                  (fun (method_ : WT.traitMethodDecl) ->
                                    method_.WT.name.WT.name)
                                  declaration.WT.methods;
                              traitParams;
                              requirements = [];
                              methods;
                            }
                            globals.traits;
                      },
                      symbols ))
      | _ -> Ok (globals, symbols))
    (base, symbols) items

(* Implementation bodies are ordinary functions in a private source module. *)
(* Methods live under the type's module, as the interpreter's do, so a body
   outside `module FileMode` still sees `FileMode.__octal`. *)
let[@warning "-4"] implementationPath path (declaration : WT.implDecl) ordinal =
  let typePath =
    match (declaration.WT.forType, List.rev path) with
    | WT.TCustom { WT.typ = { WT.name; _ }; _ }, last :: _ when last = name ->
        path
    | WT.TCustom { WT.typ = { WT.name; _ }; _ }, _ -> path @ [ name ]
    | _ -> path
  in
  typePath @ [ "__trait_impl_" ^ string_of_int ordinal ]

(* The package manager names an implementation <module>[.<Type>].<Trait>.
   Keep that location separately from the compiler's internal method path,
   which also supports multiple local implementations in one module. *)
let packageLocation path (declaration : WT.implDecl) =
  let typeName =
    match declaration.WT.forType with
    | WT.TUnit _ -> "Unit"
    | WT.TBool _ -> "Bool"
    | WT.TInt _ -> "BigInt"
    | WT.TInt8 _ -> "Int8"
    | WT.TUInt8 _ -> "UInt8"
    | WT.TInt16 _ -> "Int16"
    | WT.TUInt16 _ -> "UInt16"
    | WT.TInt32 _ -> "Int32"
    | WT.TUInt32 _ -> "UInt32"
    | WT.TInt64 _ -> "Int64"
    | WT.TUInt64 _ -> "UInt64"
    | WT.TInt128 _ -> "Int128"
    | WT.TUInt128 _ -> "UInt128"
    | WT.TFloat _ -> "Float64"
    | WT.TChar _ -> "Char"
    | WT.TString _ -> "String"
    | WT.TDateTime _ -> "DateTime"
    | WT.TUuid _ -> "Uuid"
    | WT.TBlob _ -> "Bytes"
    | WT.TList _ -> "List"
    | WT.TDict _ -> "Dict"
    | WT.TTuple _ -> "Tuple"
    | WT.TFn _ -> "Fn"
    | WT.TCustom { WT.typ = { WT.name; _ }; _ } -> name
    | WT.TVariable (_, _, (_, name)) -> name
  in
  let path =
    match List.rev path with
    | last :: _ when last = typeName -> path
    | _ -> path @ [ typeName ]
  in
  String.concat "." (path @ [ declaration.WT.trait_.WT.typ.WT.name ])

let implementationParameters (declaration : WT.implDecl) =
  let explicit = List.map fst declaration.WT.typeParams in
  List.fold_left collectWrittenTypeParams explicit
    (declaration.WT.forType :: declaration.WT.trait_.WT.typeArgs)

let materialize offset items =
  let rec loop ordinal reversed implementations = function
    | [] -> (List.rev reversed, List.rev implementations)
    | WS.Impl (path, declaration) :: rest ->
        (* Like function signatures, implementation headers bind referenced
           variables implicitly. Explicit parameters retain their order and
           bounds; methods share the resulting implementation parameters. *)
        let explicitParams = List.map fst declaration.WT.typeParams in
        let allParams = implementationParameters declaration in
        let implicitParams =
          List.filter (fun name -> not (List.mem name explicitParams)) allParams
          |> List.map (fun name -> (name, declaration.WT.range))
        in
        let declaration =
          {
            declaration with
            WT.typeParams = declaration.WT.typeParams @ implicitParams;
          }
        in
        let item = WS.Impl (path, declaration) in
        let methodPath = implementationPath path declaration ordinal in
        let methods =
          List.filter_map
            (function
              | WT.IMethod fn ->
                  Some
                    (WS.Function
                       ( methodPath,
                         {
                           fn with
                           WT.typeParams =
                             declaration.WT.typeParams @ fn.WT.typeParams;
                           bounds = declaration.WT.bounds @ fn.WT.bounds;
                         } ))
              | WT.IAlias _ -> None)
            declaration.WT.members
        in
        loop (ordinal + 1)
          (List.rev methods @ (item :: reversed))
          ((path, methodPath, declaration) :: implementations)
          rest
    | item :: rest -> loop ordinal (item :: reversed) implementations rest
  in
  loop offset [] [] items

let resolveBounds (globals : globals) path params bounds =
  ResultList.traverse
    (fun (bound : WT.typeParamBound) ->
      if not (List.mem bound.WT.param params) then
        Error ("Undeclared bound type parameter '" ^ bound.WT.param ^ "'")
      else
        let spelling = WS.qualifiedType bound.WT.trait_ in
        match resolveTrait globals path spelling with
        | None -> Error ("Unknown trait '" ^ spelling ^ "'")
        | Some (name, trait_) ->
            bind
              (ResultList.traverse
                 (resolveWrittenType globals.internalAccess globals.types path
                    (S.of_list params))
                 bound.WT.trait_.WT.typeArgs)
              (fun args ->
                let args = AST.TVar bound.WT.param :: args in
                if List.length args <> List.length trait_.traitParams then
                  Error ("Trait '" ^ name ^ "' type argument count mismatch")
                else Ok (name, args)))
    bounds

(* A pinned numeric method that forwards its parameters unchanged to a native
   builtin can share the native function identity. Keep the original trait
   declaration selected and checked, including when a method is used as a value. *)
let nativeMethodAlias (globals : globals) path (fn : WT.fnDecl)
    (signature : functionSignature) =
  match (path, fn.WT.body) with
  | ( [ "Darklang"; "Stdlib"; owner ],
      WT.EApply (_, WT.EFnName (_, callee), [], args) )
    when List.mem owner
           [
             "Int8";
             "Int16";
             "Int32";
             "Int64";
             "UInt8";
             "UInt16";
             "UInt32";
             "UInt64";
             "Float64";
           ]
         && signature.typeParams = []
         && List.length fn.WT.parameters = List.length args
         && List.for_all2
              (fun parameter argument ->
                match (parameter, argument) with
                | ( WT.FPNormal (_, parameter, _, _, _, _, _),
                    WT.EVariable (_, name) ) ->
                    parameter.WT.name = name
                | _ -> false)
              fn.WT.parameters args -> (
      let methodName = fn.WT.name.WT.name in
      let target =
        match qualifiedFnName callee with
        | [ "Builtin"; builtin ]
          when builtin = methodName
               && List.mem builtin
                    [
                      "bitwiseAnd";
                      "bitwiseOr";
                      "bitwiseXor";
                      "bitwiseNot";
                      "shiftLeft";
                      "shiftRight";
                    ] ->
            Some ("__" ^ methodName)
        | [ "Builtin"; "int64ToString" ]
          when owner = "Int64" && methodName = "display" ->
            Some "__toString"
        | [ "Builtin"; "float64ToString" ]
          when owner = "Float64" && methodName = "display" ->
            Some "__toString"
        | [ "Builtin"; "negate" ]
          when owner = "Float64" && methodName = "negate" ->
            Some "__negate"
        | _ -> None
      in
      let target =
        Option.bind target (fun methodName ->
            M.find_opt
              (String.concat "." (path @ [ methodName ]))
              globals.functions)
      in
      match target with
      | Some native
        when native.parameters = signature.parameters
             && native.return = signature.return
             && native.typeParams = [] && native.bounds = [] ->
          { signature with id = native.id }
      | _ -> signature)
  | _ -> signature

let validate (globals : globals) implementations =
  foldNamed
    (fun (_, methodPath, _) -> Some (String.concat "." methodPath))
    (fun globals (path, methodPath, (declaration : WT.implDecl)) ->
      let spelling = WS.qualifiedType declaration.WT.trait_ in
      match resolveTrait globals path spelling with
      | None -> Error ("Unknown trait '" ^ spelling ^ "'")
      | Some (traitName, trait_) ->
          let typeParams = List.map fst declaration.WT.typeParams in
          if List.length typeParams <> S.cardinal (S.of_list typeParams) then
            Error "Duplicate implementation type parameter"
          else
            let convert =
              resolveWrittenType globals.internalAccess globals.types path
                (S.of_list typeParams)
            in
            bind (convert declaration.WT.forType) (fun selfType ->
                bind
                  (ResultList.traverse convert declaration.WT.trait_.WT.typeArgs)
                  (fun args ->
                    let traitArgs = selfType :: args in
                    if List.length traitArgs <> List.length trait_.traitParams
                    then
                      Error
                        ("Trait '" ^ traitName
                       ^ "' type argument count mismatch")
                    else
                      let substitution =
                        M.of_list (List.combine trait_.traitParams traitArgs)
                      in
                      bind
                        (resolveBounds globals path typeParams
                           declaration.WT.bounds) (fun implementationBounds ->
                          let bounds =
                            implementationBounds
                            @ List.map
                                (TraitResolution.substitute substitution)
                                trait_.requirements
                          in
                          let patternVars =
                            List.fold_left
                              (fun vars typ ->
                                Types.collectTypeVarsInType typ vars)
                              [] traitArgs
                          in
                          if
                            List.exists
                              (fun param -> not (List.mem param patternVars))
                              typeParams
                          then Error "Unresolved implementation type parameter"
                          else
                            bind
                              (List.fold_left
                                 (fun result member ->
                                   bind result (fun (methods, arguments) ->
                                       let name, signature =
                                         match member with
                                         | WT.IMethod fn ->
                                             let name = fn.WT.name.WT.name in
                                             ( name,
                                               M.find_opt
                                                 (String.concat "."
                                                    (methodPath @ [ name ]))
                                                 globals.functions
                                               |> Option.map (nativeMethodAlias globals path fn) )
                                         | WT.IAlias value ->
                                             let source =
                                               match value.WT.body with
                                               | WT.EVariable (_, name) ->
                                                   Some [ name ]
                                               | WT.EFnName (_, name)
                                                 when not
                                                        (hiddenBuiltin
                                                           globals
                                                             .internalAccess
                                                           name) ->
                                                   Some (qualifiedFnName name)
                                               | _ -> None
                                             in
                                             ( value.WT.name.WT.name,
                                               Option.bind source
                                                 (resolveFunction
                                                    {
                                                      globals with
                                                      modulePath = path;
                                                    }) )
                                       in
                                       if M.mem name methods then
                                         Error
                                           ("Duplicate implementation method '"
                                          ^ name ^ "'")
                                       else
                                         match
                                           ( M.find_opt name trait_.methods,
                                             signature )
                                         with
                                         | None, _ ->
                                             Error
                                               ("Extra trait method '" ^ name
                                              ^ "'")
                                         | _, None ->
                                             Error
                                               ("Unknown implementation method \
                                                 alias '" ^ name ^ "'")
                                         | Some expected, Some actual ->
                                             let methodParams =
                                               List.filter
                                                 (fun param ->
                                                   not
                                                     (List.mem param
                                                        trait_.traitParams))
                                                 expected.typeParams
                                             in
                                             let fresh, renaming =
                                               CheckingDiagnostics
                                               .freshenTypeParams
                                                 (Some
                                                    (String.concat "."
                                                       (methodPath @ [ name ])))
                                                 methodParams
                                             in
                                             let expectedSubst =
                                               List.fold_left
                                                 (fun subst (old, fresh) ->
                                                   M.add old (AST.TVar fresh)
                                                     subst)
                                                 substitution
                                                 (List.combine methodParams
                                                    fresh)
                                             in
                                             let expectedParameters =
                                               List.map
                                                 (Types.applySubst expectedSubst)
                                                 expected.parameters
                                             and expectedReturn =
                                               Types.applySubst expectedSubst
                                                 expected.return
                                             in
                                             if
                                               Option.is_some actual.traitMethod
                                             then
                                               Error
                                                 ("Trait method signature \
                                                   mismatch: '" ^ name ^ "'")
                                             else
                                               bind
                                                 (Result.map_error
                                                    (fun error ->
                                                      "Trait method signature \
                                                       mismatch: '" ^ name
                                                      ^ "': " ^ error)
                                                    (Unification.inferTypeArgs
                                                       actual.typeParams
                                                       actual.parameters
                                                       expectedParameters
                                                       (Some actual.return)
                                                       (Some expectedReturn)))
                                                 (fun inferred ->
                                                   let actualSubst =
                                                     M.of_list
                                                       (List.combine
                                                          actual.typeParams
                                                          inferred)
                                                   in
                                                   let allowed =
                                                     bounds
                                                     @ List.map
                                                         (TraitResolution
                                                          .substitute
                                                            expectedSubst)
                                                         expected.bounds
                                                   in
                                                   let free =
                                                     List.fold_left
                                                       (fun vars typ ->
                                                         Types
                                                         .collectTypeVarsInType
                                                           typ vars)
                                                       [] inferred
                                                   in
                                                   if
                                                     List.map
                                                       (Types.applySubst
                                                          actualSubst)
                                                       actual.parameters
                                                     <> expectedParameters
                                                     || Types.applySubst
                                                          actualSubst
                                                          actual.return
                                                        <> expectedReturn
                                                     || List.exists
                                                          (fun var ->
                                                            not
                                                              (List.mem var
                                                                 (typeParams
                                                                @ fresh)))
                                                          free
                                                     || List.exists
                                                          (fun obligation ->
                                                            not
                                                              (List.mem
                                                                 (TraitResolution
                                                                  .substitute
                                                                    actualSubst
                                                                    obligation)
                                                                 allowed))
                                                          actual.bounds
                                                   then
                                                     Error
                                                       ("Trait method \
                                                         signature mismatch: '"
                                                      ^ name ^ "'")
                                                   else
                                                     let _ = renaming in
                                                     Ok
                                                       ( M.add name actual
                                                           methods,
                                                         M.add name
                                                           (inferred, fresh)
                                                           arguments ))))
                                 (Ok (M.empty, M.empty))
                                 declaration.WT.members)
                              (fun (methodFunctions, methodArguments) ->
                                match
                                  List.find_opt
                                    (fun (name, _) ->
                                      not (M.mem name methodFunctions))
                                    (M.bindings trait_.methods)
                                with
                                | Some (name, _) ->
                                    Error ("Missing trait method '" ^ name ^ "'")
                                | None ->
                                    Ok
                                      {
                                        globals with
                                        implementations =
                                          globals.implementations
                                          @ [
                                              {
                                                identity =
                                                  String.concat "." methodPath;
                                                packageLocation =
                                                  packageLocation path
                                                    declaration;
                                                traitName;
                                                selfType;
                                                traitArgs;
                                                typeParams;
                                                bounds;
                                                methodFunctions;
                                                methodArguments;
                                              };
                                            ];
                                      })))))
    globals implementations

let functions (globals : globals) =
  let leaf name = List.hd (List.rev (String.split_on_char '.' name)) in
  let selfName = function
    | AST.TInt8 -> Some "Int8"
    | AST.TInt16 -> Some "Int16"
    | AST.TInt32 -> Some "Int32"
    | AST.TInt64 -> Some "Int64"
    | AST.TInt128 -> Some "Int128"
    | AST.TInt -> Some "BigInt"
    | AST.TUInt8 -> Some "UInt8"
    | AST.TUInt16 -> Some "UInt16"
    | AST.TUInt32 -> Some "UInt32"
    | AST.TUInt64 -> Some "UInt64"
    | AST.TUInt128 -> Some "UInt128"
    | AST.TFloat64 -> Some "Float64"
    | AST.TBool -> Some "Bool"
    | AST.TString -> Some "String"
    | AST.TChar -> Some "Char"
    | AST.TBlob -> Some "Bytes"
    | AST.TDateTime -> Some "DateTime"
    | AST.TUnit -> Some "Unit"
    | AST.TList _ -> Some "List"
    | AST.TDict _ -> Some "Dict"
    | AST.TTuple _ -> Some "Tuple"
    | AST.TStream _ -> Some "Stream"
    | AST.TRecord (name, _) | AST.TSum (name, _) -> Some (leaf name)
    | AST.TVar _ | AST.TInferenceVar _ | AST.TFunction _ | AST.TNever
    | AST.TInternalRawPtr ->
        None
  in
  let aliases =
    List.fold_left
      (fun aliases (implementation : traitImplementation) ->
        let alternateLocation =
          Option.map
            (fun self ->
              let path =
                List.rev
                  (List.tl
                     (List.rev
                        (String.split_on_char '.' implementation.identity)))
              in
              let path =
                match List.rev path with
                | name :: _ when name = self -> path
                | _ -> path @ [ self ]
              in
              String.concat "." (path @ [ leaf implementation.traitName ]))
            (selfName implementation.selfType)
        in
        let locations =
          List.sort_uniq String.compare
            (implementation.packageLocation :: Option.to_list alternateLocation)
        in
        M.fold
          (fun methodName signature aliases ->
            List.fold_left
              (fun aliases location ->
                M.update
                  (location ^ "." ^ methodName)
                  (function
                    | None -> Some [ signature ]
                    | Some values -> Some (signature :: values))
                  aliases)
              aliases locations)
          implementation.methodFunctions aliases)
      M.empty globals.implementations
  in
  let functions =
    M.fold
      (fun name candidates functions ->
        match candidates with
        | [ signature ] when not (M.mem name functions) ->
            M.add name signature functions
        | _ -> functions)
      aliases globals.functions
  in
  M.fold
    (fun traitName trait_ functions ->
      M.fold
        (fun methodName signature functions ->
          M.add (traitName ^ "." ^ methodName) signature functions)
        trait_.methods functions)
    globals.traits functions

(* The upstream trait hash includes binder names, ordered method signatures,
   and bounds, but excludes declaration and parameter names. *)
let canonicalizeTraits localNames (globals : globals) =
  let shape (trait_ : traitSignature) =
    ( trait_.traitParams,
      trait_.requirements,
      List.map
        (fun name ->
          let method_ = M.find name trait_.methods in
          ( name,
            method_.typeParams,
            method_.parameters,
            method_.return,
            method_.bounds ))
        trait_.methodOrder )
  in
  let rec normalize (traits : traitSignature M.t) =
    let ordered =
      M.bindings traits
      |> List.stable_sort (fun (a, _) (b, _) ->
          Bool.compare (S.mem a localNames) (S.mem b localNames))
    in
    let _, identities =
      List.fold_left
        (fun (representatives, identities) (name, trait_) ->
          match
            List.find_opt
              (fun (_, representative) -> shape representative = shape trait_)
              representatives
          with
          | Some (_, representative) ->
              (representatives, M.add name representative.identity identities)
          | None ->
              ( (name, trait_) :: representatives,
                M.add name trait_.identity identities ))
        ([], M.empty) ordered
    in
    let obligation (name, args) =
      (Option.value ~default:name (M.find_opt name identities), args)
    in
    let rewritten =
      M.mapi
        (fun name (trait_ : traitSignature) ->
          let identity = M.find name identities in
          let representative = M.find identity traits in
          {
            trait_ with
            identity;
            requirements = List.map obligation representative.requirements;
            methods =
              M.map
                (fun (method_ : functionSignature) ->
                  { method_ with bounds = List.map obligation method_.bounds })
                representative.methods;
          })
        traits
    in
    if
      M.for_all
        (fun name (trait_ : traitSignature) ->
          trait_.identity = (M.find name traits).identity
          && shape trait_ = shape (M.find name traits))
        rewritten
    then (rewritten, obligation)
    else normalize rewritten
  in
  let traits, obligation = normalize globals.traits in
  {
    globals with
    traits;
    functions =
      M.map
        (fun (method_ : functionSignature) ->
          { method_ with bounds = List.map obligation method_.bounds })
        globals.functions;
    bounds = List.map obligation globals.bounds;
  }

let prepareBounds (globals : globals) items =
  let localNames =
    List.filter_map
      (function
        | WS.Trait (path, declaration) ->
            Some (String.concat "." (path @ [ declaration.WT.name.WT.name ]))
        | _ -> None)
      items
    |> S.of_list
  in
  foldNamed itemName
    (fun globals item ->
      match item with
      | WS.Function (path, fn) -> (
          let name = String.concat "." (path @ [ fn.WT.name.WT.name ]) in
          match M.find_opt name globals.functions with
          | None -> Crash.crash "Missing predeclared bounded function"
          | Some signature ->
              Result.map
                (fun bounds ->
                  {
                    globals with
                    functions =
                      M.add name { signature with bounds } globals.functions;
                  })
                (resolveBounds globals path signature.typeParams fn.WT.bounds))
      | WS.Trait (path, declaration) -> (
          let name =
            String.concat "." (path @ [ declaration.WT.name.WT.name ])
          in
          match M.find_opt name globals.traits with
          | None -> Crash.crash "Missing predeclared bounded trait"
          | Some trait_ ->
              bind
                (resolveBounds globals path trait_.traitParams
                   declaration.WT.bounds) (fun requirements ->
                  bind
                    (List.fold_left
                       (fun result (method_ : WT.traitMethodDecl) ->
                         bind result (fun methods ->
                             let methodName = method_.WT.name.WT.name in
                             match M.find_opt methodName methods with
                             | None ->
                                 Crash.crash
                                   "Missing predeclared bounded trait method"
                             | Some (signature : functionSignature) ->
                                 Result.map
                                   (fun bounds ->
                                     M.add methodName { signature with bounds }
                                       methods)
                                   (resolveBounds globals path
                                      signature.typeParams
                                      (declaration.WT.bounds @ method_.WT.bounds))))
                       (Ok trait_.methods) declaration.WT.methods)
                    (fun methods ->
                      Ok
                        {
                          globals with
                          traits =
                            M.add name
                              { trait_ with methods; requirements }
                              globals.traits;
                        })))
      | _ -> Ok globals)
    globals items
  (* resolveBounds already uses the identity of each inherited trait.
     Only a new trait declaration can introduce a new equivalent spelling
     whose bounds still need to be rewritten. *)
  |> Result.map (fun globals ->
      if S.is_empty localNames then globals
      else canonicalizeTraits localNames globals)

let catalog (globals : globals) symbols =
  let dispatches =
    M.fold
      (fun traitName (trait_ : traitSignature) catalog ->
        M.fold
          (fun methodName _ catalog ->
            M.add
              (traitName ^ "." ^ methodName)
              {
                TraitCatalog.traitName = trait_.identity;
                methodName;
                arity = List.length trait_.traitParams;
                saved = None;
              }
              catalog)
          trait_.methods catalog)
      globals.traits M.empty
  in
  (* The pinned display helper forwards its single argument to Display.
     Resolve it through the same trait dispatch, including for custom types. *)
  let dispatches =
    match M.find_opt "Darklang.Stdlib.Display.display" dispatches with
    | Some dispatch when M.mem "Darklang.Stdlib.display" globals.functions ->
        M.add "Darklang.Stdlib.display" dispatch dispatches
    | _ -> dispatches
  in
  let nameOf id =
    match C.functionName id symbols with
    | Some name -> name
    | None -> Crash.crash "Trait method function lost its canonical identity"
  in
  let implementations =
    List.fold_left
      (fun catalog implementation ->
        let methods =
          M.mapi
            (fun methodName (signature : functionSignature) ->
              match M.find_opt methodName implementation.methodArguments with
              | None ->
                  Crash.crash
                    "Validated method lost its generic argument mapping"
              | Some (typeArgs, methodParams) ->
                  {
                    TraitCatalog.name = nameOf signature.id;
                    typeArgs;
                    methodParams;
                  })
            implementation.methodFunctions
        in
        let identity = implementation.identity in
        M.add identity
          {
            TraitCatalog.identity;
            traitName = implementation.traitName;
            typeParams = implementation.typeParams;
            typeArgs = implementation.traitArgs;
            bounds = implementation.bounds;
            methods;
          }
          catalog)
      M.empty globals.implementations
  in
  let functionBounds =
    M.fold
      (fun name (signature : functionSignature) catalog ->
        if signature.bounds = [] then catalog
        else M.add name (signature.typeParams, signature.bounds) catalog)
      globals.functions M.empty
  in
  bind
    (foldNamed
       (fun (name, _) -> Some name)
       (fun catalog (name, (entry : typeEntry)) ->
         Result.map
           (fun bounds ->
             if bounds = [] then catalog
             else M.add name (entry.params, bounds) catalog)
           (resolveBounds globals entry.path entry.params entry.bounds))
       M.empty (M.bindings globals.types))
    (fun typeBounds ->
      let catalog =
        let sameTypes =
          M.filter_map (fun _ (entry : typeEntry) -> entry.sameAs) globals.types
        in
        {
          TraitCatalog.dispatches;
          implementations;
          functionBounds;
          savedBounds = M.empty;
          typeBounds;
          sameTypes;
        }
      in
      (* With no bounds on declared types, checkType succeeds for every
         parameter and result, including those inherited from the library. *)
      if M.is_empty typeBounds then Ok catalog
      else
        bind
          (foldNamed
             (fun (name, _) -> Some name)
             (fun () (_, (signature : functionSignature)) ->
               List.fold_left
                 (fun result typ ->
                   bind result (fun () ->
                       TraitResolution.checkType catalog signature.bounds typ))
                 (Ok ())
                 (signature.return :: signature.parameters))
             ()
             (M.bindings globals.functions))
          (fun () -> Ok catalog))

let checkSignatureBounds (globals : globals) state
    (signature : functionSignature) types =
  if signature.bounds = [] then Ok state
  else if List.length signature.typeParams <> List.length types then
    Error "Trait-bound type argument count mismatch"
  else
    let substitution = M.of_list (List.combine signature.typeParams types) in
    List.fold_left
      (fun result obligation ->
        bind result
          (WrittenCheckingState.requireTrait globals.bounds
             (TraitResolution.substitute substitution obligation)))
      (Ok state) signature.bounds

let selectNamedCall symbols name types =
  match M.find_opt name (C.traitCatalog symbols).TraitCatalog.dispatches with
  | None -> Error ("Unknown trait method '" ^ name ^ "'")
  | Some dispatch ->
      bind
        (TraitResolution.select (C.traitCatalog symbols) dispatch types)
        (fun (name, args) ->
          match C.tryFindFunctionId name symbols with
          | None -> Error ("Unresolved implementation method '" ^ name ^ "'")
          | Some id -> Ok (id, args))

let selectCall symbols traitName methodName types =
  selectNamedCall symbols (traitName ^ "." ^ methodName) types

let installSavedMethods globals catalog symbols calls =
  let signature (signature : functionSignature) : TraitCatalog.methodSignature =
    { TraitCatalog.typeParams = signature.typeParams; parameters = signature.parameters; return = signature.return }
  in
  List.fold_left
    (fun result (call : HostedTraitCalls.methodCall) ->
      bind result (fun ((globals : globals), symbols) ->
        let open HostedTraitCalls in
        let catalog = C.traitCatalog symbols in
        match
          (M.find_opt call.methodName globals.functions,
           M.find_opt call.methodName catalog.TraitCatalog.dispatches,
           M.find_opt call.targetName globals.functions)
        with
        | Some expected, Some dispatch, Some target ->
            let id, symbols = C.internFunction call.marker symbols in
            let functions = M.add call.marker { expected with id } globals.functions in
            let saved = Some { TraitCatalog.call; expected = signature expected; target = signature target } in
            let catalog =
              { catalog with
                TraitCatalog.dispatches = M.add call.marker { dispatch with TraitCatalog.saved } catalog.TraitCatalog.dispatches }
            in
            Ok ({ globals with functions }, C.withTraitCatalog catalog symbols)
        | _ ->
            Error (call.caller ^ ": cannot bind saved trait method "
                   ^ call.methodName ^ " to " ^ call.target.hash)))
    (Ok (globals, C.withTraitCatalog catalog symbols)) calls

let installSavedBounds (globals : globals) symbols calls =
  let signature (signature : functionSignature) : TraitCatalog.methodSignature =
    {
      TraitCatalog.typeParams = signature.typeParams;
      parameters = signature.parameters;
      return = signature.return;
    }
  in
  let catalog = C.traitCatalog symbols in
  let install result (call : HostedTraitCalls.boundCall) =
    bind result (fun savedBounds ->
        let instance = call.HostedTraitCalls.instance in
        match M.find_opt instance globals.functions with
        | None -> Error ("Missing saved generic function " ^ instance)
        | Some fn ->
            let covered =
              List.fold_left
                (fun result (binding : HostedTraitCalls.boundMethod) ->
                  bind result (fun entries ->
                      let traitName = binding.HostedTraitCalls.traitName in
                      let methodCall = binding.HostedTraitCalls.methodCall in
                      let candidates =
                        List.filter
                          (function
                            | name, AST.TVar param :: _ ->
                                name = traitName
                                && param = binding.HostedTraitCalls.parameter
                            | _ -> false)
                          fn.bounds
                      in
                      match
                        ( candidates,
                          M.find_opt methodCall.HostedTraitCalls.methodName
                            globals.functions,
                          M.find_opt methodCall.HostedTraitCalls.targetName
                            globals.functions )
                      with
                      | [ obligation ], Some expected, Some target ->
                          let selected =
                            {
                              TraitCatalog.call = methodCall;
                              expected = signature expected;
                              target = signature target;
                            }
                          in
                          let methods =
                            Option.value ~default:[]
                              (List.assoc_opt obligation entries)
                          in
                          if
                            List.exists
                              (fun (method_ : TraitCatalog.savedMethod) ->
                                method_.TraitCatalog.call
                                  .HostedTraitCalls.methodName
                                = methodCall.HostedTraitCalls.methodName)
                              methods
                          then
                            Error
                              (methodCall.HostedTraitCalls.caller
                             ^ ": duplicate saved bounded method "
                             ^ methodCall.HostedTraitCalls.methodName)
                          else
                            Ok
                              ((obligation, selected :: methods)
                              :: List.remove_assoc obligation entries)
                      | _ ->
                          Error
                            (methodCall.HostedTraitCalls.caller
                           ^ ": saved trait method "
                           ^ methodCall.HostedTraitCalls.methodName
                           ^ " does not match a bound of " ^ instance)))
                (Ok []) call.HostedTraitCalls.bindings
            in
            map
              (fun covered ->
                let covered =
                  List.map
                    (fun (((traitName, _) as obligation), methods) ->
                      let complete =
                        match M.find_opt traitName globals.traits with
                        | None -> false
                        | Some trait_ ->
                            List.length methods = M.cardinal trait_.methods
                      in
                      { TraitCatalog.obligation; methods; complete })
                    covered
                in
                M.add instance covered savedBounds)
              covered)
  in
  map
    (fun savedBounds ->
      C.withTraitCatalog { catalog with TraitCatalog.savedBounds } symbols)
    (List.fold_left install (Ok catalog.TraitCatalog.savedBounds) calls)

let namedMethod range traitName methodName : WT.qualifiedFnIdentifier =
  {
    WT.range;
    modules =
      List.map
        (fun name -> (({ WT.range; name } : WT.identifier), range))
        (String.split_on_char '.' traitName);
    origin = WT.Generated;
    fn = { WT.range; name = methodName };
  }

let receiverMethod (globals : globals) symbols typ methodName =
  let applicable =
    M.bindings globals.traits
    |> List.filter_map (fun (_, (trait_ : traitSignature)) ->
        let name = trait_.identity in
        if not (M.mem methodName trait_.methods) then None
        else
          let supplied =
            List.exists
              (fun (owner, args) ->
                owner = name
                && match args with self :: _ -> self = typ | [] -> false)
              globals.bounds
          in
          if supplied then Some name
          else if List.length trait_.traitParams <> 1 then
            let matches =
              M.bindings (C.traitCatalog symbols).TraitCatalog.implementations
              |> List.exists
                   (fun (_, (implementation : TraitCatalog.implementation)) ->
                     implementation.TraitCatalog.traitName = name
                     &&
                     match implementation.TraitCatalog.typeArgs with
                     | self :: _ -> (
                         match
                           TraitResolution.matchArguments [ self ] [ typ ]
                         with
                         | None -> false
                         | Some substitution ->
                             let bounds =
                               List.map
                                 (TraitResolution.substitute substitution)
                                 implementation.TraitCatalog.bounds
                             in
                             if
                               List.exists
                                 (fun (_, args) ->
                                   List.exists
                                     (fun typ ->
                                       Types.collectTypeVarsInType typ [] <> [])
                                     args)
                                 bounds
                             then true
                             else
                               Result.is_ok
                                 (TraitResolution.checkBounds
                                    (C.traitCatalog symbols) globals.bounds
                                    M.empty bounds))
                     | [] -> false)
            in
            if matches then Some name else None
          else
            match
              TraitResolution.check (C.traitCatalog symbols) globals.bounds
                (name, [ typ ])
            with
            | Ok () -> Some name
            | Error error
              when String.starts_with ~prefix:"Ambiguous implementation" error
              ->
                Some name
            | Error _ -> None)
    |> List.sort_uniq String.compare
  in
  match applicable with
  | [] -> Ok None
  | [ name ] -> Ok (Some name)
  | _ ->
      Error
        (typeText typ ^ " has more than one `" ^ methodName ^ "`: "
         ^ string_of_int (List.length applicable)
         ^ " traits declare it. Say which one you mean, as `SomeTrait."
         ^ methodName ^ "(value)`")

let proofAvailable (globals : globals) symbols traitName typ =
  Result.is_ok
    (TraitResolution.check (C.traitCatalog symbols) globals.bounds
       (traitName, [ typ ]))

let inferFromBounds (globals : globals) (signature : functionSignature) inferred
    =
  match signature.traitMethod with
  | None -> inferred
  | Some (traitName, _) -> (
      match M.find_opt traitName globals.traits with
      | None -> inferred
      | Some trait_ -> (
          let arity = List.length trait_.traitParams in
          let traitArgs = List.filteri (fun i _ -> i < arity) inferred in
          let flexible = function
            | AST.TVar name -> not (S.mem name globals.typeParams)
            | AST.TInferenceVar _ -> true
            | _ -> false
          in
          let candidates =
            List.filter_map
              (fun (name, args) ->
                if
                  name <> traitName
                  || List.length args <> List.length traitArgs
                  || not
                       (List.for_all2
                          (fun current wanted ->
                            current = wanted || flexible current)
                          traitArgs args)
                then None
                else Some args)
              globals.bounds
          in
          match candidates with
          | [ args ] ->
              let rec fill args current =
                match (args, current) with
                | [], rest -> rest
                | wanted :: bounds, typ :: rest ->
                    (if flexible typ then wanted else typ) :: fill bounds rest
                | _ -> Crash.crash "Checked trait bound inference arity changed"
              in
              fill args inferred
          | _ -> inferred))
