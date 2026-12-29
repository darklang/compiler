(* SSAAccumulatorLowering.ml - Lower recursive SSA returns through accumulators and constructor destinations. *)
[@@@warning "-4"]

open ANF
module S = SSAANF
module M = RcTypeFacts.TempMap
module FS = SpecializationIdentity.FunctionSet
module TS = ANFEffects.TempSet

let addCount a b = Int32.to_int (Int32.add (Int32.of_int a) (Int32.of_int b))

let nativeIntegerTypeName = function
  | AST.TInt8 -> Some "Int8"
  | AST.TInt16 -> Some "Int16"
  | AST.TInt32 -> Some "Int32"
  | AST.TInt64 -> Some "Int64"
  | AST.TUInt8 -> Some "UInt8"
  | AST.TUInt16 -> Some "UInt16"
  | AST.TUInt32 -> Some "UInt32"
  | AST.TUInt64 -> Some "UInt64"
  | _ -> None

let integerLiteral typ value =
  match typ with
  | AST.TInt8 ->
      IntLiteral
        (Int8
           (let bits = value land 255 in
            if bits >= 128 then bits - 256 else bits))
  | AST.TInt16 ->
      IntLiteral
        (Int16
           (let bits = value land 65535 in
            if bits >= 32768 then bits - 65536 else bits))
  | AST.TInt32 -> IntLiteral (Int32 (Int32.of_int value))
  | AST.TInt64 -> IntLiteral (Int64 (Int64.of_int value))
  | AST.TUInt8 -> IntLiteral (UInt8 (value land 255))
  | AST.TUInt16 -> IntLiteral (UInt16 (value land 65535))
  | AST.TUInt32 ->
      IntLiteral (UInt32 (Int64.logand (Int64.of_int value) 0xffffffffL))
  | AST.TUInt64 -> IntLiteral (UInt64 (Int64.of_int value))
  | _ ->
      Crash.crash
        ("Tail-recursion accumulator requested a non-native integer literal \
          for "
        ^ StructuralFormat.semanticType typ)

type constructorLayerKind =
  | TupleLayer of atom list
  | RecordLayer of recordDescriptor * atom list

type constructorLayer = {
  resultId : tempId;
  kind : constructorLayerKind;
  holeIndex : int;
  resultType : AST.semanticType;
  childType : AST.semanticType;
}

type constructorContext = {
  callArgs : atom list;
  prefix : (tempId * cExpr) list;
  layersInsideOut : constructorLayer list;
}

let tryConstructorContext funcName returnType bindings returnedId :
    constructorContext option =
  let allocationFields = function
    | TupleAlloc fields -> Some (TupleLayer fields, fields)
    | RecordAlloc (descriptor, fields) ->
        Some (RecordLayer (descriptor, fields), fields)
    | _ -> None
  in
  let childType kind holeIndex expectedResultType isDirectCall =
    match kind with
    | RecordLayer (descriptor, _) ->
        Option.map snd
          (if holeIndex < 0 then None
           else List.nth_opt descriptor.fields holeIndex)
    | TupleLayer fields -> (
        match
          (expectedResultType, isDirectCall, holeIndex, List.length fields)
        with
        | AST.TSum _, true, 1, 2 -> Some returnType
        | _ -> None)
  in
  let indexed = List.mapi (fun index binding -> (index, binding)) bindings in
  let calls =
    List.filter_map
      (fun (index, (tid, cexpr)) ->
        match cexpr with
        | Call (target, args) when target = funcName -> Some (index, tid, args)
        | _ -> None)
      indexed
  in
  match calls with
  | [ (callIndex, callId, callArgs) ] ->
      let rec drop n xs =
        if n = 0 then xs
        else
          match xs with
          | _ :: rest -> drop (n - 1) rest
          | [] -> invalid_arg "List.skip"
      in
      let suffix = drop (callIndex + 1) bindings in
      let rec collect previousId remaining layers =
        match remaining with
        | [] -> (
            match layers with
            | (outerId, _, _) :: _ when outerId = returnedId ->
                Some (List.rev layers)
            | _ -> None)
        | (resultId, cexpr) :: rest ->
            Option.bind (allocationFields cexpr) (fun (kind, fields) ->
                let holes =
                  List.filter_map
                    (fun (index, atom) ->
                      match atom with
                      | Var id when id = previousId -> Some index
                      | _ -> None)
                    (List.mapi (fun index atom -> (index, atom)) fields)
                in
                match holes with
                | [ holeIndex ] ->
                    collect resultId rest ((resultId, kind, holeIndex) :: layers)
                | _ -> None)
      in
      Option.bind (collect callId suffix []) (fun rawLayers ->
          let rec assign expectedResult remaining assigned =
            match remaining with
            | [] -> Some assigned
            | (resultId, kind, holeIndex) :: rest ->
                Option.bind
                  (childType kind holeIndex expectedResult (rest = []))
                  (fun expectedChild ->
                    let layer : constructorLayer =
                      {
                        resultId;
                        kind;
                        holeIndex;
                        resultType = expectedResult;
                        childType = expectedChild;
                      }
                    in
                    assign expectedChild rest (layer :: assigned))
          in
          Option.map
            (fun layersInsideOut ->
              let rec take n xs =
                if n = 0 then []
                else
                  match xs with
                  | first :: rest -> first :: take (n - 1) rest
                  | [] -> invalid_arg "List.take"
              in
              { callArgs; prefix = take callIndex bindings; layersInsideOut })
            (assign returnType (List.rev rawLayers) []))
  | _ -> None

let freshHelperName occupiedNames generatedNames funcName =
  let rec choose suffix =
    let candidate =
      funcName ^ "$trmo" ^ if suffix = 0 then "" else string_of_int suffix
    in
    if
      StringOrder.Map.mem candidate occupiedNames
      || StringOrder.Set.mem candidate generatedNames
    then choose (addCount suffix 1)
    else candidate
  in
  choose 0

let planTailRecursionModuloHelpers nextFunctionOrdinal functionNames functionIds
    eligibleFunctions =
  let originals =
    List.map
      (fun id ->
        match FunctionIdMap.tryFind id functionNames with
        | Some name -> (id, name)
        | None -> Crash.crash "Accumulator helper source has no function name")
      (FS.elements eligibleFunctions)
    |> List.stable_sort (fun (_, a) (_, b) -> StringOrder.compare a b)
  in
  let reversed, _ =
    List.fold_left
      (fun (acc, generated) (id, name) ->
        let helperName = freshHelperName functionIds generated name in
        ((id, helperName) :: acc, StringOrder.Set.add helperName generated))
      ([], StringOrder.Set.empty)
      originals
  in
  let helperNames = List.rev reversed in
  let allocated =
    AST.allocateFunctionIdsFromOrdinal nextFunctionOrdinal
      (List.to_seq (List.map snd helperNames))
  in
  FunctionIdMap.ofList
    (List.map
       (fun (id, name) ->
         let helperId =
           match StringOrder.Map.find_opt name allocated with
           | Some id -> id
           | None -> Crash.crash "Accumulator helper identity was not allocated"
         in
         (id, (name, helperId)))
       helperNames)

type fresh = { vars : varGen; types : AST.semanticType M.t }

let fresh typ state =
  let id, vars = freshVar state.vars in
  (id, { vars; types = M.add id typ state.types })

let initialFresh (func : S.functionDef) =
  { vars = S.freshValueGenerator func; types = func.S.freshValueTypes }

let param id typ : typedParam = { id; typ }

let arguments (func : S.functionDef) =
  List.map (fun (p : typedParam) -> Var p.id) func.S.typedParams

let withBlocks (func : S.functionDef) typedParams blocks state =
  let known =
    List.fold_left
      (fun known (p : typedParam) -> M.add p.id p.typ known)
      M.empty typedParams
  in
  let freshValueTypes =
    S.LabelMap.fold
      (fun _ block known ->
        let known =
          List.fold_left
            (fun known (p : typedParam) -> M.add p.id p.typ known)
            known block.S.parameters
        in
        List.fold_left
          (fun known (id, _) ->
            match M.find_opt id state.types with
            | Some typ -> M.add id typ known
            | None -> Crash.crash "Accumulator rewrite lost a value type")
          known block.S.operations)
      blocks known
  in
  { func with S.typedParams; blocks; freshValueTypes }

let wrapper (func : S.functionDef) operations result state =
  let block : S.block =
    {
      S.label = func.S.entry;
      parameters = [];
      operations;
      terminator = S.Return (Var result);
    }
  in
  withBlocks func func.S.typedParams
    (S.LabelMap.singleton block.S.label block)
    state

let rewriteBlocks (func : S.functionDef) state rewrite =
  S.LabelMap.fold
    (fun label block (blocks, state) ->
      let block, state = rewrite label block state in
      (S.LabelMap.add label block blocks, state))
    func.S.blocks (S.LabelMap.empty, state)

let helper (func : S.functionDef) (name, id) parameters blocks state =
  withBlocks { func with S.id; name }
    (func.S.typedParams @ parameters)
    blocks state

let returnWith (block : S.block) operations result =
  { block with S.operations; terminator = S.Return result }

let returnArms (func : S.functionDef) recognize =
  S.LabelMap.filter_map
    (fun _ block ->
      match block.S.terminator with
      | S.Return (Var result) -> recognize block.S.operations result
      | _ -> None)
    func.S.blocks

let countCalls (func : S.functionDef) isTarget =
  S.LabelMap.fold
    (fun _ block count ->
      List.fold_left
        (fun count (_, operation) ->
          match operation with
          | Call (target, _) when isTarget target -> addCount count 1
          | _ -> count)
        count block.S.operations)
    func.S.blocks 0

let covers calls perArm arms =
  (not (S.LabelMap.is_empty arms)) && calls = perArm * S.LabelMap.cardinal arms

let selfCalls target operations =
  List.filter_map
    (function
      | id, Call (callee, args) when callee = target -> Some (id, args)
      | _ -> None)
    operations

let terminalOperation bindings result =
  match List.fold_left (fun _ binding -> Some binding) None bindings with
  | Some (id, operation) when id = result -> Some operation
  | _ -> None

let independent id operations =
  List.for_all
    (fun (_, operation) -> not (ANFEffects.cexprUsesTemp id operation))
    operations

let afterCall id result operations =
  let tail = List.drop_while (fun (defined, _) -> defined <> id) operations in
  match tail with
  | _ :: rest -> List.filter (fun (defined, _) -> defined <> result) rest
  | [] -> Crash.crash "Accumulator arm lost its recursive call"

type scalarArm = {
  first : (tempId * atom list) option;
  call : tempId;
  args : atom list;
  result : tempId;
  operation : binOp;
  operand : atom;
}

let siblingAddition target operations result =
  match (terminalOperation operations result, selfCalls target operations) with
  | Some (Prim (Add, Var left, Var right)), [ (first, firstArgs); (call, args) ]
    when ((left = first && right = call) || (left = call && right = first))
         && independent call (afterCall call result operations) ->
      Some
        {
          first = Some (first, firstArgs);
          call;
          args;
          result;
          operation = Add;
          operand = Var first;
        }
  | _ -> None

let isIntegerParameterOrLiteral params = function
  | IntLiteral _ -> true
  | Var id -> TS.mem id params
  | _ -> false

let wrappedScalar target params operation operations result =
  match (terminalOperation operations result, selfCalls target operations) with
  | Some (Prim (primitive, left, right)), [ (call, args) ]
    when primitive = operation ->
      let trailing = afterCall call result operations in
      let available =
        independent call trailing
        && List.for_all
             (function
               | _, (Atom _ | TypedAtom _ | Prim _ | UnaryPrim _) -> true
               | _ -> false)
             trailing
      in
      let operand =
        match (left, right) with
        | Var id, operand when id = call -> Some operand
        | operand, Var id when id = call && operation = Mul -> Some operand
        | _ -> None
      in
      Option.bind operand (fun operand ->
          if available && isIntegerParameterOrLiteral params operand then
            Some { first = None; call; args; result; operation; operand }
          else None)
  | _ -> None

let transformScalar (func : S.functionDef) ((_, target) as identity) operation
    arms =
  let typ = func.S.returnType in
  let initial = integerLiteral typ (if operation = Mul then 1 else 0) in
  let accumulator, state = fresh typ (initialFresh func) in
  let blocks, state =
    rewriteBlocks func state (fun label block state ->
        match (S.LabelMap.find_opt label arms, block.S.terminator) with
        | Some arm, _ ->
            let next, state = fresh typ state in
            let operations =
              List.concat_map
                (fun ((id, _) as binding) ->
                  if id = arm.result then []
                  else if id = arm.call then
                    [
                      (next, Prim (arm.operation, Var accumulator, arm.operand));
                      (id, Call (target, arm.args @ [ Var next ]));
                    ]
                  else
                    match arm.first with
                    | Some (first, args) when first = id ->
                        [ (id, Call (target, args @ [ initial ])) ]
                    | _ -> [ binding ])
                block.S.operations
            in
            (returnWith block operations (Var arm.call), state)
        | None, S.Return result ->
            let combined, state = fresh typ state in
            let combine = if operation = Sub then Add else operation in
            ( returnWith block
                (block.S.operations
                @ [ (combined, Prim (combine, Var accumulator, result)) ])
                (Var combined),
              state )
        | None, _ -> (block, state))
  in
  let result, state = fresh typ state in
  [
    wrapper func
      [ (result, Call (target, arguments func @ [ initial ])) ]
      result state;
    helper func identity [ param accumulator typ ] blocks state;
  ]

let lowerScalar func identity calls =
  let params =
    TS.of_list
      (List.filter_map
         (fun (p : typedParam) ->
           if p.typ = func.S.returnType then Some p.id else None)
         func.S.typedParams)
  in
  let addition = returnArms func (siblingAddition func.S.id) in
  if covers calls 2 addition then transformScalar func identity Add addition
  else
    let multiplication = returnArms func (wrappedScalar func.S.id params Mul) in
    if covers calls 1 multiplication then
      transformScalar func identity Mul multiplication
    else
      let subtraction = returnArms func (wrappedScalar func.S.id params Sub) in
      if covers calls 1 subtraction then
        transformScalar func identity Sub subtraction
      else [ func ]

let allocationWithHole layer placeholder =
  let replace =
    List.mapi (fun index value ->
        if index = layer.holeIndex then Var placeholder else value)
  in
  match layer.kind with
  | TupleLayer fields -> TupleAlloc (replace fields)
  | RecordLayer (descriptor, fields) -> RecordAlloc (descriptor, replace fields)

let constructorArm target (context : constructorContext) destination root state
    =
  let rec build reversed destination root state = function
    | layer :: rest ->
        let placeholder, state = fresh layer.childType state in
        let pointer, state = fresh AST.TInternalRawPtr state in
        let state =
          {
            state with
            types = M.add layer.resultId layer.resultType state.types;
          }
        in
        let offset = IntLiteral (Int64 (Int64.of_int (8 * layer.holeIndex))) in
        let reversed =
          (pointer, FixedBlockToRawPtr (Var layer.resultId))
          :: (layer.resultId, allocationWithHole layer placeholder)
          :: (placeholder, TypedAtom (IntLiteral (Int64 0L), layer.childType))
          :: reversed
        in
        let root = Option.value ~default:layer.resultId root in
        let reversed, state =
          match destination with
          | None -> (reversed, state)
          | Some (pointer, offset) ->
              let store, state = fresh AST.TUnit state in
              ( ( store,
                  RawSlotInit
                    (pointer, offset, Var layer.resultId, layer.resultType) )
                :: reversed,
                state )
        in
        build reversed (Some (Var pointer, offset)) (Some root) state rest
    | [] -> (
        match (destination, root) with
        | Some (pointer, offset), Some root ->
            let offsetId, state = fresh AST.TInt64 state in
            let resultType =
              match M.find_opt root state.types with
              | Some typ -> typ
              | None -> Crash.crash "Constructor accumulator lost its root type"
            in
            let result, state = fresh resultType state in
            let call =
              Call
                (target, context.callArgs @ [ pointer; Var offsetId; Var root ])
            in
            ( context.prefix @ List.rev reversed
              @ [ (offsetId, Atom offset); (result, call) ],
              Var result,
              state )
        | _ -> Crash.crash "Constructor accumulator has no destination")
  in
  build [] destination root state (List.rev context.layersInsideOut)

let lowerConstructors (func : S.functionDef) ((_, target) as identity) calls =
  let typ = func.S.returnType in
  let arms = returnArms func (tryConstructorContext func.S.id typ) in
  if not (covers calls 1 arms) then [ func ]
  else
    let destination, state = fresh AST.TInternalRawPtr (initialFresh func) in
    let offset, state = fresh AST.TInt64 state in
    let root, state = fresh typ state in
    let blocks, state =
      rewriteBlocks func state (fun label block state ->
          match (S.LabelMap.find_opt label arms, block.S.terminator) with
          | Some context, _ ->
              let operations, result, state =
                constructorArm target context
                  (Some (Var destination, Var offset))
                  (Some root) state
              in
              (returnWith block operations result, state)
          | None, S.Return result ->
              let store, state = fresh AST.TUnit state in
              ( returnWith block
                  (block.S.operations
                  @ [
                      ( store,
                        RawSlotInit (Var destination, Var offset, result, typ)
                      );
                    ])
                  (Var root),
                state )
          | None, _ -> (block, state))
    in
    let wrapperBlocks, state =
      rewriteBlocks func state (fun label block state ->
          match S.LabelMap.find_opt label arms with
          | None -> (block, state)
          | Some context ->
              let operations, result, state =
                constructorArm target context None None state
              in
              (returnWith block operations result, state))
    in
    [
      withBlocks func func.S.typedParams wrapperBlocks state;
      helper func identity
        [
          param destination AST.TInternalRawPtr;
          param offset AST.TInt64;
          param root typ;
        ]
        blocks state;
    ]

type listArm = {
  call : tempId;
  args : atom list;
  result : tempId;
  push : AST.functionId;
  element : atom;
}

let listPrepend pushes target operations result =
  match (terminalOperation operations result, selfCalls target operations) with
  | Some (Call (push, [ Var list; element ])), [ (call, args) ]
    when call = list && FunctionIdMap.containsKey push pushes ->
      let trailing = afterCall call result operations in
      let available =
        match element with
        | Var id -> id <> call && not (List.mem_assoc id trailing)
        | _ -> true
      in
      (* Moving the prepend before recursion needs its element to dominate
         the recursive call. Effects after the call keep their source order. *)
      if
        available && independent call trailing
        && List.for_all
             (function
               | _, (Atom _ | TypedAtom _ | Prim _ | UnaryPrim _) -> true
               | _ -> false)
             trailing
      then Some { call; args; result; push; element }
      else None
  | _ -> None

let lowerList pushes (func : S.functionDef) ((_, target) as identity) calls =
  let arms = returnArms func (listPrepend pushes func.S.id) in
  if
    (not (covers calls 1 arms))
    || countCalls func (fun id -> FunctionIdMap.containsKey id pushes) <> calls
  then [ func ]
  else
    let finish =
      match S.LabelMap.min_binding_opt arms with
      | Some (_, arm) -> FunctionIdMap.tryFind arm.push pushes
      | None -> None
    in
    match finish with
    | None -> [ func ]
    | Some finish ->
        let typ = func.S.returnType in
        let cellType = AST.TTuple [ typ ] in
        let accumulator, state = fresh typ (initialFresh func) in
        let cell, state = fresh cellType state in
        let offset = IntLiteral (Int64 0L) in
        let blocks, state =
          rewriteBlocks func state (fun label block state ->
              match (S.LabelMap.find_opt label arms, block.S.terminator) with
              | Some arm, _ ->
                  let next, state = fresh typ state in
                  let operations =
                    List.concat_map
                      (fun ((id, _) as binding) ->
                        if id = arm.result then []
                        else if id = arm.call then
                          [
                            ( next,
                              Call (arm.push, [ Var accumulator; arm.element ])
                            );
                            ( id,
                              Call (target, arm.args @ [ Var next; Var cell ])
                            );
                          ]
                        else [ binding ])
                      block.S.operations
                  in
                  (returnWith block operations (Var arm.call), state)
              | None, S.Return result ->
                  let store, state = fresh AST.TUnit state in
                  ( returnWith block
                      (block.S.operations
                      @ [ (store, RawSlotInit (Var cell, offset, result, typ)) ]
                      )
                      (Var accumulator),
                    state )
              | None, _ -> (block, state))
        in
        let empty, state = fresh typ state in
        let suffixCell, state = fresh cellType state in
        let reversed, state = fresh typ state in
        let suffix, state = fresh typ state in
        let result, state = fresh typ state in
        [
          wrapper func
            [
              (empty, TypedAtom (offset, typ));
              (suffixCell, TupleAlloc [ Var empty ]);
              ( reversed,
                Call (target, arguments func @ [ Var empty; Var suffixCell ]) );
              (suffix, TupleGet (Var suffixCell, 0));
              (result, Call (finish, [ Var reversed; Var suffix ]));
            ]
            result state;
          helper func identity
            [ param accumulator typ; param cell cellType ]
            blocks state;
        ]

let listPushKernels functions =
  let pushPrefix = "Darklang.Stdlib.List.push_" in
  StringOrder.Map.fold
    (fun name id kernels ->
      if String.starts_with ~prefix:pushPrefix name then
        let n = String.length pushPrefix in
        let reverse =
          "Darklang.Stdlib.List.__reverseInto_"
          ^ String.sub name n (String.length name - n)
        in
        match StringOrder.Map.find_opt reverse functions with
        | Some finish -> FunctionIdMap.add id finish kernels
        | None -> kernels
      else kernels)
    functions FunctionIdMap.empty

let lower next (context : ANFConstants.optimizeContext) eligible
    externalFunctions functions =
  let eligible, next =
    List.fold_left
      (fun (local, next) (func : S.functionDef) ->
        let local =
          if FS.mem func.S.id eligible then FS.add func.S.id local else local
        in
        let ordinal =
          AST.nextFunctionIdOrdinal (AST.functionIdValue func.S.id)
        in
        ( local,
          if Int64.unsigned_compare ordinal next > 0 then ordinal else next ))
      (FS.empty, next) functions
  in
  if FS.is_empty eligible then functions
  else
    let helpers =
      planTailRecursionModuloHelpers next context.ANFConstants.functionNames
        context.ANFConstants.functionIds eligible
    in
    let pushes = lazy (listPushKernels externalFunctions) in
    List.concat_map
      (fun (func : S.functionDef) ->
        match FunctionIdMap.tryFind func.S.id helpers with
        | None -> [ func ]
        | Some identity -> (
            let calls = countCalls func (( = ) func.S.id) in
            if calls = 0 then [ func ]
            else
              match func.S.returnType with
              | AST.TRecord _ | AST.TSum _ ->
                  lowerConstructors func identity calls
              | AST.TList _ -> lowerList (Lazy.force pushes) func identity calls
              | typ when Option.is_some (nativeIntegerTypeName typ) ->
                  lowerScalar func identity calls
              | _ -> [ func ]))
      functions
