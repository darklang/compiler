(* SSAIntrinsics.ml - Canonicalize fixed-width arithmetic in typed SSA. *)
[@@@warning "-4"]

open ANF
module S = SSAANF
module M = RcTypeFacts.TempMap

type arithmeticIntrinsic = { operandType : AST.semanticType; operation : binOp }

let nativeIntegerTypes =
  [
    ("Int8", AST.TInt8);
    ("Int16", AST.TInt16);
    ("Int32", AST.TInt32);
    ("Int64", AST.TInt64);
    ("UInt8", AST.TUInt8);
    ("UInt16", AST.TUInt16);
    ("UInt32", AST.TUInt32);
    ("UInt64", AST.TUInt64);
  ]

let arithmeticOperations =
  [ ("add", Add); ("subtract", Sub); ("multiply", Mul); ("divide", Div) ]

let intrinsicFunctions functionIds functions =
  FunctionIdMap.ofList
    (List.concat_map
       (fun (typeName, operandType) ->
         List.filter_map
           (fun (operationName, operation) ->
             let name = "Darklang.Stdlib." ^ typeName ^ ".__" ^ operationName in
             Option.map
               (fun id ->
                 match FunctionIdMap.tryFind id functions with
                 | Some (_, AST.TFunction ([ left; right ], result))
                   when left = operandType && right = operandType
                        && result = operandType ->
                     (id, { operandType; operation })
                 | _ ->
                     Crash.crash
                       ("Arithmetic intrinsic " ^ name
                      ^ " has an unexpected signature"))
               (StringOrder.Map.find_opt name functionIds))
           arithmeticOperations)
       nativeIntegerTypes)

let canonicalizeCExpr intrinsics = function
  | ( Call (target, [ left; right ])
    | BorrowedCall (target, [ left; right ])
    | TailCall (target, [ left; right ]) ) as cexpr -> (
      match FunctionIdMap.tryFind target intrinsics with
      | Some intrinsic -> Prim (intrinsic.operation, left, right)
      | None -> cexpr)
  | cexpr -> cexpr

(* Keep the name callable when it appears as a first-class reference. *)
let canonicalize functionIds functions definitions =
  let intrinsics = intrinsicFunctions functionIds functions in
  List.map
    (fun (func : S.functionDef) ->
      match FunctionIdMap.tryFind func.S.id intrinsics with
      | None ->
          let blocks =
            S.LabelMap.map
              (fun block ->
                {
                  block with
                  S.operations =
                    List.map
                      (fun (id, operation) ->
                        (id, canonicalizeCExpr intrinsics operation))
                      block.S.operations;
                })
              func.S.blocks
          in
          { func with S.blocks }
      | Some intrinsic -> (
          match func.S.typedParams with
          | [ left; right ]
            when left.typ = intrinsic.operandType
                 && right.typ = intrinsic.operandType
                 && func.S.returnType = intrinsic.operandType ->
              let result, _ = freshVar (S.freshValueGenerator func) in
              let block : S.block =
                {
                  S.label = func.S.entry;
                  parameters = [];
                  operations =
                    [
                      ( result,
                        Prim (intrinsic.operation, Var left.id, Var right.id) );
                    ];
                  terminator = S.Return (Var result);
                }
              in
              {
                func with
                S.blocks = S.LabelMap.singleton block.S.label block;
                freshValueTypes =
                  M.of_list
                    [
                      (left.id, left.typ);
                      (right.id, right.typ);
                      (result, func.S.returnType);
                    ];
              }
          | _ ->
              Crash.crash
                ("Arithmetic intrinsic adapter " ^ func.S.name
               ^ " has an unexpected SSA signature")))
    definitions
