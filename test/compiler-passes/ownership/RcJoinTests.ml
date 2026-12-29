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
