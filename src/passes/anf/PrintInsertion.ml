(* PrintInsertion.ml - Add generated output and layout probes to SSA before RC. *)
[@@@warning "-4"]

module A = ANF
module S = SSAANF
module Types = RcTypeFacts.TempMap

let resolveFunction functionIds name =
  match StringOrder.Map.find_opt name functionIds with
  | Some id -> id
  | None -> Crash.crash ("Print helper '" ^ name ^ "' has no allocated identity")

let displayHelper elemType =
  match ListDisplay.getDisplayStringFunc elemType with
  | Some name -> name
  | None ->
      Crash.crash
        ("Unsupported list result display element type: "
        ^ CheckingDiagnostics.typeToString elemType)

let outputOperations resolve emit returnType value =
  let print value typ = emit AST.TUnit (A.Print (value, typ)) in
  let format name =
    let id, call = emit AST.TString (A.Call (resolve name, [ value ])) in
    [ call; snd (print (A.Var id) AST.TString) ]
  in
  match (value, returnType) with
  | A.UnitLiteral, _ | _, (AST.TUnit | AST.TNever) -> []
  | _, AST.TSum ("Darklang.Stdlib.Option.Option", [ AST.TList elemType ]) ->
      let helper = resolve (displayHelper elemType) in
      (* The native renderer refers to the helper through the printed type. *)
      let _, reference =
        emit
          (AST.TFunction ([ AST.TList elemType ], AST.TString))
          (A.Atom (A.FuncRef helper))
      in
      [ reference; snd (print value returnType) ]
  | _, AST.TList elemType -> format (displayHelper elemType)
  | _, AST.TFloat64 -> format "Darklang.Stdlib.Float64.__toString"
  | _, AST.TDateTime -> format "Darklang.Stdlib.DateTime.__toString"
  | _, AST.TSum ("Uuid", []) -> format "Darklang.Stdlib.Uuid.__toString"
  | _, AST.TSum ("Float32", []) -> format "Darklang.Stdlib.Float32.__display"
  | _, AST.TSum ("Decimal", []) -> format "Darklang.Stdlib.Decimal.__display"
  | _ -> [ snd (print value returnType) ]

let insertInFunction functionIds functionNames ctx probe (func : S.functionDef)
    =
  let types = ref func.S.freshValueTypes in
  let next =
    ref
      (A.VarGen
         (Types.fold
            (fun (A.TempId id) _ next -> max next (id + 1))
            !types 4000))
  in
  let emit typ operation =
    let id, gen = A.freshVar !next in
    next := gen;
    types := Types.add id typ !types;
    (id, (id, operation))
  in
  let isRenderer id =
    Option.fold ~none:false
      ~some:(String.starts_with ~prefix:"__dark_render_eval_")
      (FunctionIdMap.tryFind id functionNames)
  in
  let printWord value = snd (emit AST.TUnit (A.Print (value, AST.TInt64))) in
  let tupleWord value index =
    let operation = A.TupleGet (value, index) in
    let typ =
      match
        RcTypeFacts.inferCExprType
          (RcTypeFacts.withTempTypes ctx !types)
          operation
      with
      | Some typ -> typ
      | None -> Crash.crash "Layout probe requires a typed tuple field"
    in
    let id, binding = emit typ operation in
    let print = printWord (A.Var id) in
    [ binding; print ]
  in
  let observeTuple value =
    let first = tupleWord value 0 in
    let _, separator =
      emit AST.TUnit (A.StdoutWrite (A.StringLiteral "|", false))
    in
    let second = tupleWord value 1 in
    first @ (separator :: second)
  in
  let probeOperations operations =
    let observe =
      match probe with
      | CompilerOptions.NoNativeLayoutProbe -> None
      | CompilerOptions.RootWord -> Some (fun value -> [ printWord value ])
      | CompilerOptions.TupleWords -> Some observeTuple
    in
    match observe with
    | None -> operations
    | Some observe ->
        List.concat_map
          (function
            | (_, A.Call (callee, [ value ])) as call when isRenderer callee ->
                observe value @ [ call ]
            | operation -> [ operation ])
          operations
  in
  let blocks =
    S.LabelMap.map
      (fun (block : S.block) ->
        let operations = probeOperations block.S.operations in
        let operations =
          match block.S.terminator with
          | S.Return value ->
              operations
              @ outputOperations
                  (resolveFunction functionIds)
                  emit func.S.returnType value
          | S.Jump _ | S.Branch _ -> operations
        in
        { block with S.operations })
      func.S.blocks
  in
  { func with S.blocks; freshValueTypes = !types }

let insertInEntry functionIds functionNames ctx probe entry functions =
  let rec insert = function
    | [] -> Error "Entry function not found for SSA print insertion"
    | (func : S.functionDef) :: rest when func.S.id = entry ->
        Ok (insertInFunction functionIds functionNames ctx probe func :: rest)
    | func :: rest -> Result.map (List.cons func) (insert rest)
  in
  insert functions
