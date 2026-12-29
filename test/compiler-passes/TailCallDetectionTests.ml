(* TailCallDetectionTests.ml - Verify ownership-safe tail calls in SSA blocks. *)
[@@@warning "-4-42"]

open Dark_compiler
open MemoryModel
open ANF
module S = SSAANF

let fn = TestIds.functionIdForName
let entry = S.Label 0
let id index = TempId index
let var index = Var (id index)
let int value = IntLiteral (Int64 value)
let parameter index typ : typedParam = { id = id index; typ }
let tupleType = AST.TTuple [ AST.TInt64; AST.TInt64 ]

let metadata typ =
  let plan = MemoryPlanning.rcReleasePlanOfType StringOrder.Map.empty typ in
  {
    releasePlanTypeKey = ReleasePlanFingerprint.rcReleasePlanTypeKey typ plan;
    releasePlan = Some plan;
    sourceType = Some typ;
  }

let inc index =
  RefCountInc (var index, 16, GenericHeap, Some (metadata tupleType))

let dec index =
  RefCountDec (var index, 16, GenericHeap, Some (metadata tupleType))

let transform name typedParams returnType result operations =
  let block : S.block =
    {
      S.label = entry;
      parameters = [];
      operations =
        List.map (fun (index, operation) -> (id index, operation)) operations;
      terminator = S.Return (var result);
    }
  in
  let func : S.functionDef =
    {
      S.id = fn name;
      name;
      typedParams;
      returnType;
      returnOwnership = OwnedReturn;
      entry;
      blocks = S.LabelMap.singleton entry block;
      freshValueTypes = RcTypeFacts.TempMap.empty;
      entryRetained = [];
    }
  in
  match
    S.LabelMap.find_opt entry
      (SSATailCallDetection.detect FunctionIdMap.empty func).S.blocks
  with
  | Some block -> List.map snd block.S.operations
  | None -> Crash.crash "Tail-call fixture lost its entry block"

let testNonSelfTailCallMovesDecBeforeTailCall () =
  let callee = fn "callee" in
  match
    transform "caller"
      [ parameter 0 AST.TInt64 ]
      AST.TInt64 2
      [
        (1, TupleAlloc [ var 0; int 1L ]);
        (2, Call (callee, [ var 0 ]));
        (3, dec 1);
      ]
  with
  | [ TupleAlloc _; RefCountDec (released, _, _, _); TailCall (target, _) ]
    when released = var 1 && target = callee ->
      Ok ()
  | _ -> Error "Expected cleanup before the sibling tail call"

let testIndirectTailCallMovesDecBeforeTailCall () =
  match
    transform "caller"
      [ parameter 0 AST.TInt64 ]
      AST.TInt64 3
      [
        (1, Atom (FuncRef (fn "callee")));
        (2, TupleAlloc [ var 0; int 1L ]);
        (3, IndirectCall (var 1, [ var 0 ]));
        (4, dec 2);
      ]
  with
  | [
   Atom _;
   TupleAlloc _;
   RefCountDec (released, _, _, _);
   IndirectTailCall (target, _);
  ]
    when released = var 2 && target = var 1 ->
      Ok ()
  | _ -> Error "Expected cleanup before the indirect tail call"

let testClosureCallInTailPositionBecomesClosureTailCall () =
  let params =
    [
      parameter 0 (AST.TFunction ([ AST.TInt64 ], AST.TInt64));
      parameter 1 AST.TInt64;
    ]
  in
  match
    transform "closureCaller" params AST.TInt64 2
      [ (2, ClosureCall (var 0, [ var 1 ])) ]
  with
  | [ ClosureTailCall (target, [ argument ]) ]
    when target = var 0 && argument = var 1 ->
      Ok ()
  | _ -> Error "Expected the closure and argument to survive tail-call lowering"

let testOwnedTransferDeclinesMismatchedArity () =
  let caller = fn "caller" in
  match
    transform "caller"
      [ parameter 0 tupleType ]
      tupleType 3
      [
        (1, inc 0);
        (2, dec 0);
        (3, Call (caller, [ var 0; int 1L; int 2L ]));
        (4, dec 0);
      ]
  with
  | [ RefCountInc _; RefCountDec _; Call (target, _); RefCountDec _ ]
    when target = caller ->
      Ok ()
  | _ ->
      Error "Mismatched arity must preserve the ordinary call and its cleanup"

let replacementCall secondArgument secondCleanup =
  transform "caller"
    [ parameter 0 tupleType; parameter 1 tupleType ]
    tupleType 8
    ([
       (4, inc 0);
       (5, inc 1);
       (6, dec 0);
       (7, dec 1);
       (2, TupleAlloc [ int 1L; int 2L ]);
       (3, TupleAlloc [ int 3L; int 4L ]);
       (8, Call (fn "caller", [ var 2; secondArgument ]));
       (9, dec 2);
     ]
    @ Option.to_list secondCleanup)

let testOwnedTransferRequiresOneToOneCleanupAccounting () =
  if
    List.exists
      (function Call (target, _) -> target = fn "caller" | _ -> false)
      (replacementCall (var 2) None)
  then Ok ()
  else Error "One replacement edge must not transfer into two owned parameters"

let testOwnedTransferAcceptsMultipleExactlyMatchedCleanups () =
  let operations = replacementCall (var 3) (Some (10, dec 3)) in
  match List.rev operations with
  | TailCall (target, arguments) :: _
    when target = fn "caller" && arguments = [ var 2; var 3 ] ->
      Ok ()
  | _ ->
      Error
        "Each replacement argument should transfer to its matched owned \
         parameter"

let testRetainedProjectionAllowsSelfTailCall () =
  let listType = AST.TList AST.TInt64 in
  let parentType = AST.TTuple [ listType ] in
  let operations =
    transform "loop"
      [ parameter 0 listType ]
      AST.TInt64 4
      [
        (1, TupleAlloc [ var 0 ]);
        (2, TupleGet (var 1, 0));
        (3, RefCountInc (var 2, 24, TaggedList, Some (metadata listType)));
        (4, Call (fn "loop", [ var 2 ]));
        (5, RefCountDec (var 1, 8, GenericHeap, Some (metadata parentType)));
      ]
  in
  match List.rev operations with
  | TailCall (target, [ argument ]) :: RefCountDec (source, _, _, _) :: _
    when target = fn "loop" && argument = var 2 && source = var 1 ->
      Ok ()
  | _ -> Error "The retained projection should outlive the release of its owner"

let tests =
  [
    ( "non-self tailcall moves dec before tailcall",
      testNonSelfTailCallMovesDecBeforeTailCall );
    ( "indirect tailcall moves dec before tailcall",
      testIndirectTailCallMovesDecBeforeTailCall );
    ( "tail-position closure call forms ClosureTailCall",
      testClosureCallInTailPositionBecomesClosureTailCall );
    ( "owned transfer declines mismatched arity",
      testOwnedTransferDeclinesMismatchedArity );
    ( "owned transfer requires one-to-one cleanup accounting",
      testOwnedTransferRequiresOneToOneCleanupAccounting );
    ( "owned transfer accepts multiple exactly matched cleanups",
      testOwnedTransferAcceptsMultipleExactlyMatchedCleanups );
    ( "retained projection allows self tailcall",
      testRetainedProjectionAllowsSelfTailCall );
  ]
