(* Named records, field access, and source-ordered record updates. *)
[@@@warning "-4"]

module WT = WrittenTypes
module C = CheckedAST
open! WT
open! C
module M = StringOrder.Map
module S = StringOrder.Set
open! WrittenTypeSupport

let bind = Result.bind
let map = Result.map

let rec declarationFieldsForInference globals (entry : typeEntry) =
  match entry.definition with
  | WT.TDRecord fields ->
      ResultList.traverse
        (fun ((field : WT.recordFieldSyntax), _) ->
          map
            (fun typ -> (snd field.name, typ))
            (resolveWrittenType globals.internalAccess globals.types entry.path
               (S.of_list entry.params) field.typ))
        fields
  | WT.TDAlias target ->
      bind
        (resolveWrittenType globals.internalAccess globals.types entry.path
           (S.of_list entry.params) target)
        (function
          | AST.TRecord (name, args) -> (
              match M.find_opt name globals.types with
              | Some entry when List.length entry.params = List.length args ->
                  let subst = M.of_list (List.combine entry.params args) in
                  map
                    (List.map (fun (name, typ) ->
                         (name, Types.applyTypeArguments subst typ)))
                    (declarationFieldsForInference globals entry)
              | _ -> Error ("Unknown record type '" ^ name ^ "'"))
          | _ -> Error "Expected a record type")
  | _ -> Error "Expected a record type"

let checkField ~update check symbols fieldName typ value =
  let expected = Some typ in
  let renderValue symbols = function
    | C.StringLiteral value -> quoteDiagnosticLiteral ~preview:(8, 11) '"' value
    | value -> Option.value ~default:"" (diagnosticLiteral symbols value)
  in
  explainMismatch ~renderValue check symbols expected value
    (check symbols expected value)
    (fun wanted actual value ->
      let actual = withArticle actual in
      let actual = if value = "" then actual else value ^ " (" ^ actual ^ ")" in
      (if update then "Failed to create updated record." else "Failed to create record.")
      ^ " Expected " ^ typeText wanted ^ " for field `" ^ fieldName
      ^ "`, but got " ^ actual)

let checkFields ~update check globals locals symbols canonical declared fields =
  List.fold_left
    (fun result (fieldName, value) ->
      bind result (fun (reversed, seen, symbols) ->
          if fieldName = "" then
            Error (if update then "Empty key in record update" else "Empty key in record creation")
          else if S.mem fieldName seen then
            Error ("Duplicate field `" ^ fieldName ^ "`")
          else
            match M.find_opt fieldName declared with
            | None -> Error ("No field named `" ^ fieldName ^ "` in " ^ canonical)
            | Some (index, typ) ->
                map
                  (fun (typ, value, symbols) ->
                    let id, symbols =
                      WrittenCheckingState.internField canonical fieldName index
                        symbols
                    in
                    ((id, (typ, value)) :: reversed, S.add fieldName seen, symbols))
                  (checkField ~update (check globals locals) symbols fieldName
                     typ value)))
    (Ok ([], S.empty, symbols))
    fields

let record check literal globals locals symbols expected
    (name : WT.qualifiedTypeIdentifier) fields =
  let infer () =
    bind (findNamedType globals name) (fun (canonical, entry) ->
        let concrete =
          match expected with
          | Some ((AST.TRecord (wanted, args) | AST.TSum (wanted, args)) as typ)
            ->
              wanted = canonical
              && List.length args = List.length entry.params
              && not (Unification.containsTVar typ)
          | _ -> false
        in
        if concrete || entry.params = [] then Ok (None, symbols)
        else
          bind (declarationFieldsForInference globals entry) (fun declared ->
              let byName = M.of_list declared in
              let inference =
                List.fold_left
                  (fun result (_, (_, fieldName), value) ->
                    bind result (fun (patterns, actuals, symbols) ->
                        match M.find_opt fieldName byName with
                        | None ->
                            if fieldName = "" then Error "Empty key in record creation"
                            else Error ("No field named `" ^ fieldName ^ "` in " ^ canonical)
                        | Some pattern ->
                            let context, symbols =
                              WrittenCheckingState.freshenType S.empty pattern
                                symbols
                            in
                            map
                              (fun (actual, _, symbols) ->
                                (pattern :: patterns, actual :: actuals, symbols))
                              (checkField ~update:false (check globals locals) symbols
                                 fieldName context value)))
                  (Ok ([], [], symbols))
                  fields
              in
              (* The inferred field types can contain fresh variables. Carry
                 their constraints into the pass that checks the actual fields. *)
              bind inference (fun (patterns, actuals, symbols) ->
                  let freshParams, renaming =
                    CheckingDiagnostics.freshenTypeParams (Some canonical)
                      entry.params
                  in
                  map (fun args -> (Some args, symbols))
                    (Unification.inferTypeArgs freshParams
                       (List.map
                          (CheckingDiagnostics.applyTypeVarRenaming renaming)
                          (List.rev patterns))
                       (List.rev actuals) None None))))
  in
  bind
    (if name.typeArgs = [] then infer () else Ok (None, symbols))
    (fun (inferred, symbols) ->
      bind (resolveNamedType globals expected name inferred)
        (fun (canonical, entry, args) ->
          let declarations =
            match entry.kind with
            | SumKind -> Error ("Expected a record, but " ^ canonical ^ " is not one")
            | _ -> recordFields globals.internalAccess globals.types entry args
          in
          bind declarations (fun declarations ->
              let declared =
                M.of_list
                  (List.mapi
                     (fun index (name, typ) -> (name, (index, typ)))
                     declarations)
              in
              let typeId, symbols =
                WrittenCheckingState.internType canonical symbols
              in
              bind
                (checkFields ~update:false check globals locals symbols canonical declared
                   (List.map
                      (fun (_, (_, name), value) -> (name, value))
                      fields))
                (fun (reversed, seen, symbols) ->
                  let evaluated = List.rev reversed in
                  let fields =
                    C.completeRecordFields typeId (List.length declarations)
                      (List.map (fun (id, (_, value)) -> (id, value)) evaluated)
                  in
                  let fields =
                    Result.map_error
                      (fun error ->
                        match
                          List.find_opt
                            (fun (name, _) -> not (S.mem name seen))
                            declarations
                        with
                        | Some (name, _) ->
                            "Missing field `" ^ name ^ "` in record "
                            ^ canonical
                        | None -> error)
                      fields
                  in
                  bind fields (fun complete ->
                      let reference : C.recordReference =
                        { typeId; typeArgs = List.map C.checkedType args }
                      in
                      match firstAbortingOperand (List.map snd evaluated) with
                      | Some abort -> literal expected symbols AST.TNever abort
                      | None ->
                          literal expected symbols
                            (AST.TRecord (canonical, args))
                            (C.RecordLiteral (reference, complete)))))))

(* The one non-generic record type with a field of this name, if there is
   exactly one: the type of a value read as `x.field` before anything else
   says what `x` is, as a hosted local fn's unannotated parameter. *)
let recordWithField globals fieldName =
  let candidates =
    M.fold
      (fun canonical (entry : typeEntry) found ->
        if entry.kind <> RecordKind || entry.params <> [] then found
        else
          match recordFields globals.internalAccess globals.types entry [] with
          | Ok fields when List.exists (fun (name, _) -> name = fieldName) fields
            ->
              canonical :: found
          | _ -> found)
      globals.types []
  in
  match candidates with [ canonical ] -> Some canonical | _ -> None

let unresolvedReceiver = "Field access requires a record value"

let access check literal globals locals symbols expected record fieldName =
  bind (check globals locals symbols None record) (fun (typ, record, symbols) ->
      let symbols =
        if WrittenCheckingState.hasPendingInteger symbols typ then
          WrittenCheckingState.defaultRelatedIntegers [ typ ] symbols
        else symbols
      in
      let typ = WrittenCheckingState.resolve symbols typ in
      let actualType () =
        let symbols = WrittenCheckingState.defaultRelatedIntegers [ typ ] symbols in
        WrittenCheckingState.resolve symbols typ
      in
      bind
        (match typ with
        | AST.TInferenceVar _ -> (
            match recordWithField globals fieldName with
            | Some canonical ->
                let known = AST.TRecord (canonical, []) in
                map (fun symbols -> (known, symbols))
                  (WrittenCheckingState.constrain typ known symbols)
            | None -> Ok (typ, symbols))
        | _ -> Ok (typ, symbols))
      @@ fun (typ, symbols) ->
      match typ with
      | AST.TNever -> literal expected symbols AST.TNever record
      | _ when fieldName = "" -> Error "Field name is empty"
      | AST.TTuple fields -> (
          match int_of_string_opt fieldName with
          | Some index
            when index > 0
                 && index <= List.length fields
                 && string_of_int index = fieldName -> (
              match List.nth_opt fields (index - 1) with
              | Some fieldType ->
                  literal expected symbols fieldType
                    (C.TupleAccess (record, index - 1))
              | None -> Crash.crash "Validated tuple index has no field")
          | _ ->
              Error
                (Printf.sprintf
                   "Tried to access element .%s of a tuple with %d elements; tuple elements are numbered from .1"
                   fieldName (List.length fields)))
      | AST.TRecord (canonical, args) -> (
          match M.find_opt canonical globals.types with
          | None -> Error ("Unknown record type '" ^ canonical ^ "'")
          | Some entry ->
              bind (recordFields globals.internalAccess globals.types entry args)
                (fun fields ->
                  match
                    List.find_opt
                      (fun (_, (name, _)) -> name = fieldName)
                      (List.mapi (fun index value -> (index, value)) fields)
                  with
                  | None ->
                      Error ("Tried to access field `" ^ fieldName ^ "`, but it doesn't exist on " ^ canonical)
                  | Some (index, (_, typ)) ->
                      let id, symbols =
                        WrittenCheckingState.internField canonical fieldName
                          index symbols
                      in
                      literal expected symbols typ (C.RecordAccess (record, id)))
          )
      | AST.TInferenceVar _ | AST.TVar _ -> Error unresolvedReceiver
      | _ ->
          let actual = actualType () in
          let hint =
            match actual with
            | AST.TString -> ". Use a function from `Stdlib.String` instead, such as `Stdlib.String.length(s)`"
            | AST.TList _ -> ". Use a function from `Stdlib.List` instead, such as `Stdlib.List.map(xs, f)`"
            | AST.TDict _ -> ". Use a function from `Stdlib.Dict` instead, such as `Stdlib.Dict.get(d, key)`"
            | _ -> ""
          in
          Error
            ("Cannot read a field of " ^ withArticle actual
             ^ "; only records and tuples have fields" ^ hint))

let update check literal globals locals symbols expected record updates =
  bind (check globals locals symbols None record) (fun (typ, record, symbols) ->
      match typ with
      | AST.TRecord (canonical, args) -> (
          match M.find_opt canonical globals.types with
          | None -> Error ("Unknown record type '" ^ canonical ^ "'")
          | Some entry ->
              bind (recordFields globals.internalAccess globals.types entry args)
                (fun fields ->
                  let declared =
                    M.of_list
                      (List.mapi
                         (fun index (name, typ) -> (name, (index, typ)))
                         fields)
                  in
                  bind
                    (checkFields ~update:true check globals locals symbols canonical declared
                       (List.map
                          (fun ((_, name), _, value) -> (name, value))
                          updates))
                    (fun (reversed, _, symbols) ->
                      let evaluated = List.rev reversed in
                      match
                        firstAbortingOperand ((typ, record) :: List.map snd evaluated)
                      with
                      | Some abort -> literal expected symbols AST.TNever abort
                      | None ->
                          literal expected symbols typ
                            (C.RecordUpdate
                               ( record,
                                 List.map (fun (id, (_, value)) -> (id, value))
                                   evaluated )))))
      | _ ->
          let symbols = WrittenCheckingState.defaultRelatedIntegers [ typ ] symbols in
          Error
            ("Only a record can be updated with `{ ... with ... }`, but this is "
             ^ withArticle (WrittenCheckingState.resolve symbols typ)))
