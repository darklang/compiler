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

let verifyTransfers =
  RcSSAContractVerification.verifyTransfers
    ~eligibleTransfer:
      (RcSSAConsumingCalls.eligibleTransfer (context FunctionIdMap.empty))

let testConsumingCalls () =
  let module S = SSAANF in
  let worker = TestIds.functionIdForName "consume" in
  let signature : OwnedIR.callSignature =
    {
      OwnedIR.parameters = [ OwnedIR.ConsumedCallParameter ];
      result = OwnedIR.ProducedCallResult;
    }
  in
  let replace = TestIds.functionIdForName "replace" in
  let mixed =
    {
      signature with
      OwnedIR.parameters =
        [ OwnedIR.ConsumedCallParameter; OwnedIR.BorrowedCallParameter ];
    }
  in
  let contracts =
    FunctionIdMap.ofList [ (worker, signature); (replace, mixed) ]
  in
  let input = A.TempId 1 in
  let typ = AST.TList AST.TString in
  let block label operations terminator =
    let label = S.Label label in
    (label, { S.label; parameters = []; operations; terminator })
  in
  let loop = TestIds.functionIdForName "loop" in
  let check ?(owner = worker) ?(entryRetained = []) ?(typ = typ) blocks =
    let func : S.functionDef =
      {
        S.id = owner;
        name = "consume";
        typedParams = [ { A.id = input; typ } ];
        returnType = typ;
        returnOwnership = A.OwnedReturn;
        entry = S.Label 0;
        blocks = S.LabelMap.of_list blocks;
        freshValueTypes =
          F.TempMap.of_list
            [
              (input, typ);
              (A.TempId 2, typ);
              (A.TempId 3, typ);
              (A.TempId 5, AST.TInternalRawPtr);
              (A.TempId 6, AST.TInt64);
              (A.TempId 7, AST.TInternalRawPtr);
              (A.TempId 11, AST.TInt64);
              (A.TempId 8, AST.TTuple [ AST.TString; AST.TInt64 ]);
              (A.TempId 9, AST.TString);
            ];
        entryRetained;
      }
    in
    verifyTransfers contracts func
  in
  let reject ?owner ?entryRetained ?typ reason blocks =
    match check ?owner ?entryRetained ?typ blocks with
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
  (* Testing a tag does not transfer a reference. It still needs a live
     owner and must not authorize exposing a raw pointer. *)
  let ints = AST.TList AST.TInt64 in
  let test =
    (A.TempId 4, A.Prim (A.Neq, A.Var input, A.IntLiteral (A.Int64 0L)))
  in
  let* () = check ~typ:ints [ block 0 [ test; consume 2 ] result ] in
  let* () =
    reject ~typ:ints "live owner" [ block 0 [ consume 2; test ] result ]
  in
  let var id = A.Var (A.TempId id) in
  let word n = A.IntLiteral (A.Int64 n) in
  let loads =
    [
      (A.TempId 5, A.ListToRawPtr (A.Var input));
      (A.TempId 6, A.RawGet (var 5, word 16L, None));
      (A.TempId 7, A.ListToRawPtr (var 6));
      (A.TempId 11, A.RawGet (var 7, word 0L, None));
    ]
  in
  let* () = check ~typ:ints [ block 0 (loads @ [ consume 2 ]) result ] in
  let* () =
    let escape = (A.TempId 12, A.Atom (var 6)) in
    reject ~typ:ints "unsupported escape"
      [ block 0 (loads @ [ consume 2; escape ]) result ]
  in
  let* () =
    reject "unsupported escape" [ block 0 (loads @ [ consume 2 ]) result ]
  in
  let* () =
    reject ~typ:(AST.TList (AST.TStream AST.TString))
      "wrong consumed argument type"
      [ block 0 [ consume 2 ] result ]
  in
  let* () =
    reject
      ~typ:(AST.TTuple [ typ; AST.TStream AST.TString ])
      "wrong consumed argument type"
      [ block 0 [ consume 2 ] result ]
  in
  (* The checked update borrows a string from a tuple. Dropping that tuple
     before the call leaves the list transfer balanced but the string dead. *)
  let tuple = A.Var (A.TempId 8) in
  let make = (A.TempId 8, A.Call (TestIds.functionIdForName "make", [])) in
  let word = (A.TempId 9, A.TupleGet (tuple, 0)) in
  let dropTuple =
    (A.TempId 10, A.RefCountDec (tuple, 16, MemoryModel.GenericHeap, None))
  in
  let update =
    (A.TempId 2, A.Call (replace, [ A.Var input; A.Var (A.TempId 9) ]))
  in
  let* () = check [ block 0 [ make; word; update; dropTuple ] result ] in
  let* () =
    reject "borrowed argument"
      [ block 0 [ make; word; dropTuple; update ] result ]
  in
  let* () = check [ block 0 [] (S.Return (A.Var input)) ] in
  let* () = reject "undischarged" [ block 0 [] empty ] in
  let* () = reject "undischarged" [ block 0 [ consume 2 ] empty ] in
  let* () = reject "live owner" [ block 0 [ consume 2; consume 3 ] result ] in
  let* () = reject "live owner" [ block 0 [ consume 2; borrow ] result ] in
  (* The ordinary ABI borrows the parameter. Only a backedge to a
     retained slot takes the result of the worker without a release. *)
  let backedge call =
    let inc = A.RefCountInc (A.Var input, 24, MemoryModel.TaggedList, None) in
    [
      block 0
        [ (A.TempId 4, inc); consume 2; (A.TempId 3, call) ]
        (S.Return (A.Var (A.TempId 3)));
    ]
  in
  let args = [ A.Var (A.TempId 2) ] in
  let tail = backedge (A.TailCall (loop, args)) in
  let* () = check ~owner:loop ~entryRetained:[ input ] tail in
  let* () = reject ~owner:loop "undischarged" tail in
  let* () =
    reject ~owner:loop ~entryRetained:[ input ] "undischarged"
      (backedge (A.Call (loop, args)))
  in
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

let testParallelTransfers () =
  let module S = SSAANF in
  let worker = TestIds.functionIdForName "parallel" in
  let signature : OwnedIR.callSignature =
    {
      OwnedIR.parameters =
        [
          OwnedIR.UnmanagedCallParameter;
          OwnedIR.ConsumedCallParameter;
          OwnedIR.ConsumedCallParameter;
        ];
      result = OwnedIR.ProducedCallResult;
    }
  in
  let contracts = FunctionIdMap.ofList [ (worker, signature) ] in
  let typ = AST.TList AST.TInt64 in
  let param i : A.typedParam = { A.id = A.TempId i; typ } in
  let var i = A.Var (A.TempId i) in
  let empty = A.IntLiteral (A.Int64 0L) in
  let block label parameters operations terminator =
    let label = S.Label label in
    (label, { S.label; parameters; operations; terminator })
  in
  let check ?(emit = false) blocks =
    let func : S.functionDef =
      {
        S.id = worker;
        name = "parallel";
        typedParams =
          [ { A.id = A.TempId 0; typ = AST.TInt64 }; param 1; param 2 ];
        returnType = typ;
        returnOwnership = A.OwnedReturn;
        entry = S.Label 0;
        blocks = S.LabelMap.of_list blocks;
        freshValueTypes =
          F.TempMap.of_list (List.init 5 (fun n -> (A.TempId (n + 1), typ)));
        entryRetained = [];
      }
    in
    let func =
      if emit then
        RcSSARefCountInsertion.insertBlockLocal
          (context FunctionIdMap.empty)
          (RcValueFacts.TempSet.of_list [ A.TempId 1; A.TempId 2 ])
          (RcSSARefCountInsertion.ConsumingEntry
             (TestIds.functionIdForName "base"))
          func
      else func
    in
    verifyTransfers contracts func
  in
  let drop n =
    (A.TempId 6, A.RefCountDec (var n, 24, MemoryModel.TaggedList, None))
  in
  let retain n =
    (A.TempId 7, A.RefCountInc (var n, 24, MemoryModel.TaggedList, None))
  in
  let edge a b = S.Jump (S.Label 1, [ var a; var b ]) in
  let loop args =
    [
      block 0 [] [] (edge 1 2);
      block 1
        [ param 3; param 4 ]
        []
        (S.Branch (A.BoolLiteral true, S.Label 2, S.Label 3));
      block 2 [] [] args;
      block 3 [] [ drop 4 ] (S.Return (var 3));
    ]
  in
  let reject blocks =
    match check blocks with
    | Error message when Text.contains message "live owner" -> Ok ()
    | Error message -> Error message
    | Ok () -> Error "A single unit funded two transfers"
  in
  (* Both arms can enter block 3. Only the direct edge from block 0
     owes a drop of argument 2, which the other predecessor already used. *)
  let* () =
    check ~emit:true
      [
        block 0 [] [] (S.Branch (A.BoolLiteral true, S.Label 1, S.Label 3));
        block 1 []
          [
            (A.TempId 5, A.Call (TestIds.functionIdForName "observe", [ var 2 ]));
          ]
          (S.Jump (S.Label 3, []));
        block 3 [] [] (S.Return (var 1));
      ]
  in
  let* () =
    check ~emit:true
      [
        block 0 [] [] (edge 1 2);
        block 1 [ param 3; param 4 ] [] (S.Return (var 3));
      ]
  in
  let* () = check (loop (edge 4 3)) in
  let* () = reject (loop (edge 3 3)) in
  let repeated operations =
    [
      block 0 []
        (operations
        @ [ drop 2; (A.TempId 5, A.TailCall (worker, [ empty; var 1; var 1 ])) ]
        )
        (S.Return (var 5));
    ]
  in
  let* () =
    check ~emit:true
      [
        block 0 [] [] (edge 1 2);
        block 1
          [ param 3; param 4 ]
          []
          (S.Branch (A.BoolLiteral true, S.Label 2, S.Label 3));
        block 2 [] [] (edge 4 3);
        block 3 [] [] (S.Return (var 3));
      ]
  in
  let* () = reject (repeated []) in
  let* () = check (repeated [ retain 1 ]) in
  let* () =
    check
      [
        block 0 [] [ drop 2; retain 1 ] (edge 1 1);
        block 1 [ param 3; param 4 ] [ drop 3 ] (S.Return (var 4));
      ]
  in
  let alias = (A.TempId 3, A.Atom (var 1)) in
  check [ block 0 [] [ alias; drop 2 ] (S.Return (var 3)) ]

(* A loan may cross forwarding calls. Its final reader cannot retain the
   result, release a possible owner first, or spend it at a consuming call. *)
let testProjectedLoans () =
  let module S = SSAANF in
  let xs = AST.TList AST.TInt64 in
  let pair = AST.TTuple [ xs; AST.TInt64 ] in
  let entry = S.Label 0 in
  let var n = A.Var (A.TempId n) in
  let make name returnOwnership returnType operations result : S.functionDef =
    let block =
      {
        S.label = entry;
        parameters = [];
        operations;
        terminator = S.Return (var result);
      }
    in
    {
      S.id = TestIds.functionIdForName name;
      name;
      returnOwnership;
      returnType;
      typedParams = [ { A.id = A.TempId 1; typ = pair } ];
      blocks = S.LabelMap.singleton entry block;
      entry;
      entryRetained = [];
      freshValueTypes =
        F.TempMap.of_list
          [ (A.TempId 1, pair); (A.TempId 2, xs); (A.TempId 3, AST.TInt64) ];
    }
  in
  let loan target = (A.TempId 2, A.BorrowedCall (target.S.id, [ var 1 ])) in
  let getter =
    make "get" A.BorrowedReturn xs [ (A.TempId 2, A.TupleGet (var 1, 0)) ] 2
  in
  let forward = make "forward" A.BorrowedReturn xs [ loan getter ] 2 in
  let observer = TestIds.functionIdForName "length" in
  let read = (A.TempId 3, A.Call (observer, [ var 2 ])) in
  let drop =
    (A.TempId 4, A.RefCountDec (var 1, 16, MemoryModel.GenericHeap, None))
  in
  let caller ops = make "read" A.OwnedReturn AST.TInt64 ops 3 in
  let check ?(contracts = FunctionIdMap.empty) caller =
    RcSSABorrowedCalls.verify contracts [ getter; forward; caller ]
  in
  let reject = function
    | Error _ -> Ok ()
    | Ok () -> Error "Accepted an invalid projected loan"
  in
  let* () = check (caller [ loan forward; read ]) in
  let* () = reject (check (caller [ loan forward; drop; read ])) in
  let* () =
    reject (check (make "escape" A.OwnedReturn xs [ loan forward; read ] 2))
  in
  let* () =
    reject
      (check
         (make "invalid" A.BorrowedReturn xs
            [ (A.TempId 2, A.Call (observer, [])) ]
            2))
  in
  let signature : OwnedIR.callSignature =
    {
      OwnedIR.parameters = [ OwnedIR.ConsumedCallParameter ];
      result = OwnedIR.UnmanagedCallResult;
    }
  in
  let contracts = FunctionIdMap.ofList [ (observer, signature) ] in
  reject (check ~contracts (caller [ loan forward; read ]))
