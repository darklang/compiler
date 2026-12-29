(* RcJoinTests.ml - Verify SSA join construction and branch cleanup. *)
[@@@warning "-4-42"]

open Dark_compiler
module A = ANF
module F = RcTypeFacts

let ( let* ) = Result.bind

let context funcs =
  F.create StringOrder.Map.empty StringOrder.Map.empty StringOrder.Map.empty
    funcs StringOrder.Map.empty StringOrder.Map.empty StringOrder.Map.empty

let testJumpToMissingContinuation () =
  let definition : LoweringCode.definition =
    {
      LoweringCode.id = AST.functionId 1L;
      name = "missingJoin";
      typedParams = [];
      returnType = AST.TInt64;
      returnOwnership = A.OwnedReturn;
      body = LoweringCode.jump (A.TempId 1, A.IntLiteral (A.Int64 7L));
    }
  in
  match
    SSAOwnershipTestHelpers.construct (context FunctionIdMap.empty) definition
  with
  | Error message when Text.contains message "jump target" -> Ok ()
  | Error error -> Error ("Unexpected SSA construction error: " ^ error)
  | Ok _ ->
      Error "SSA construction accepted a jump to an undefined continuation"

let joinValue = A.IntLiteral (A.Int64 7L)
let tempText (A.TempId id) = "TempId " ^ string_of_int id

let testJoinCleanupPaths () =
  let child = AST.TTuple [ AST.TInt64 ] in
  let observe = TestIds.functionIdForName "observe" in
  let ctx =
    context
      (FunctionIdMap.ofList
         [ (observe, ("observe", AST.TFunction ([ AST.TInt64 ], AST.TUnit))) ])
  in
  let owner = A.TempId 10
  and local = A.TempId 11
  and borrowed = A.TempId 12
  and flag = A.TempId 13 in
  let target : A.typedParam = { A.id = A.TempId 14; typ = AST.TInt64 } in
  let definition : LoweringCode.definition =
    {
      LoweringCode.id = TestIds.functionIdForName "joinCleanup";
      name = "joinCleanup";
      returnType = child;
      returnOwnership = A.OwnedReturn;
      typedParams =
        [ { A.id = borrowed; typ = child }; { A.id = flag; typ = AST.TBool } ];
      body =
        LoweringCode.let_
          ( owner,
            A.TupleAlloc [ joinValue ],
            LoweringCode.join
              ( target,
                LoweringCode.let_
                  ( A.TempId 15,
                    A.Call (observe, [ A.Var target.A.id ]),
                    LoweringCode.branch
                      ( A.Var flag,
                        LoweringCode.return (A.Var owner),
                        LoweringCode.return (A.Var borrowed) ) ),
                LoweringCode.let_
                  ( local,
                    A.TupleAlloc [ joinValue ],
                    LoweringCode.jump (target.A.id, joinValue) ) ) );
    }
  in
  let* transformed = SSAOwnershipTestHelpers.transform ctx definition in
  let event = function
    | _, A.RefCountDec (A.Var id, _, _, _) -> Some ("dec:" ^ tempText id)
    | _, A.RefCountInc (A.Var id, _, _, _) -> Some ("inc:" ^ tempText id)
    | _, A.Call (name, _) when name = observe -> Some "observe"
    | _ -> None
  in
  let actual =
    SSAOwnershipTestHelpers.returningPaths transformed
    |> List.map (fun (operations, returned) ->
        (List.filter_map event operations, returned))
  in
  let expected =
    [
      ([ "dec:" ^ tempText local; "observe" ], A.Var owner);
      ( [
          "dec:" ^ tempText local;
          "observe";
          "dec:" ^ tempText owner;
          "inc:" ^ tempText borrowed;
        ],
        A.Var borrowed );
    ]
  in
  if actual = expected then Ok ()
  else
    Error
      ("Unexpected join cleanup paths: "
      ^ StructuralFormat.format
          (StructuralValue.Sequence
             (List.map
                (fun (events, atom) ->
                  StructuralValue.Tuple
                    [
                      StructuralValue.Sequence
                        (List.map
                           (fun event -> StructuralValue.Text event)
                           events);
                      ANFTestFormatting.aNF_atom atom;
                    ])
                actual)))

let testConsumingCalls () =
  let module S = SSAANF in
  let worker = TestIds.functionIdForName "consume" in
  let signature : OwnedIR.callSignature =
    {
      OwnedIR.parameters = [ OwnedIR.ConsumedCallParameter ];
      result = OwnedIR.ProducedCallResult;
    }
  in
  let contracts = FunctionIdMap.ofList [ (worker, signature) ] in
  let input = A.TempId 1 in
  let typ = AST.TList AST.TInt64 in
  let block label operations terminator =
    let label = S.Label label in
    (label, { S.label; parameters = []; operations; terminator })
  in
  let check blocks =
    let func : S.functionDef =
      {
        S.id = worker;
        name = "consume";
        typedParams = [ { A.id = input; typ } ];
        returnType = typ;
        returnOwnership = A.OwnedReturn;
        entry = S.Label 0;
        blocks = S.LabelMap.of_list blocks;
        freshValueTypes =
          F.TempMap.of_list
            [ (input, typ); (A.TempId 2, typ); (A.TempId 3, typ) ];
        entryRetained = [];
      }
    in
    RcSSAContractVerification.verifyTransfers contracts func
  in
  let reject reason blocks =
    match check blocks with
    | Error message when Text.contains message reason -> Ok ()
    | Error message -> Error ("Unexpected transfer error: " ^ message)
    | Ok () -> Error ("Accepted invalid transfer: " ^ reason)
  in
  let consume id = (A.TempId id, A.Call (worker, [ A.Var input ])) in
  let observe = TestIds.functionIdForName "length" in
  let borrow = (A.TempId 4, A.Call (observe, [ A.Var input ])) in
  let result = S.Return (A.Var (A.TempId 2)) in
  let empty = S.Return (A.IntLiteral (A.Int64 0L)) in
  let* () = check [ block 0 [ borrow; consume 2 ] result ] in
  let* () = check [ block 0 [] (S.Return (A.Var input)) ] in
  let* () = reject "undischarged" [ block 0 [] empty ] in
  let* () = reject "live owner" [ block 0 [ consume 2; consume 3 ] result ] in
  let* () = reject "live owner" [ block 0 [ consume 2; borrow ] result ] in
  let alias = (A.TempId 6, A.Atom (A.Var input)) in
  let useAlias = (A.TempId 7, A.Call (observe, [ A.Var (A.TempId 6) ])) in
  let* () = reject "alias" [ block 0 [ alias; consume 2; useAlias ] result ] in
  let join = S.Jump (S.Label 3, []) in
  let drop = A.RefCountDec (A.Var input, 24, MemoryModel.TaggedList, None) in
  reject "predecessors"
    [
      block 0 [] (S.Branch (A.BoolLiteral true, S.Label 1, S.Label 2));
      block 1 [ (A.TempId 5, drop) ] join;
      block 2 [] join;
      block 3 [] empty;
    ]
