(* RefCountInsertionTests.ml - Register memory and ANF ownership test groups. *)
[@@@warning "-42"]

open RcJoinTests

let tests =
  [
    ("A projected loan ends at a borrowing scalar read", testProjectedLoans);
    ("A block edge or tail call spends every unit once", testParallelTransfers);
    ( "Consuming calls require balanced transfers on every path",
      testConsumingCalls );
    ( "Join cleanup releases locals at transfer and enclosing owners after \
       continuation",
      testJoinCleanupPaths );
    ( "SSA construction rejects an undefined continuation",
      testJumpToMissingContinuation );
  ]
  @ MemoryShapeTests.tests
  @ [
    ( "inferCExprType Call returns function return type",
      RcTypeFactTests.testInferCallReturnsFunctionReturnType );
    ( "malformed raw_get intrinsic does not infer Int64",
      RcTypeFactTests.testMalformedRawGetIntrinsicDoesNotInferInt64 );
    ( "fresh owned value transfers into raw slot",
      CleanupTests.testFreshOwnedValueTransfersIntoRawSlot );
    ( "raw slot retains value used after initialization",
      CleanupTests.testRawSlotRetainsValueUsedAfterInitialization );
    ( "raw slot retains fresh Stream value",
      CleanupTests.testRawSlotRetainsFreshStreamValue );
    ( "branch-local TempId reuse uses current RC type context",
      CleanupTests.testBranchLocalTempReuseUsesCurrentTypeContext );
    ( "returned aggregate transfers owned value through alias",
      CleanupTests.testReturnedAggregateTransfersOwnedValueThroughAlias );
    ( "returned aggregate transfers owned value through typed alias",
      CleanupTests.testReturnedAggregateTransfersOwnedValueThroughTypedAlias );
    ( "returned aggregate retains ownership-producing Stream alias",
      CleanupTests.testReturnedAggregateRetainsOwnershipProducingStreamAlias );
    ( "returned aggregate transfers owned value after borrowed use",
      CleanupTests.testReturnedAggregateTransfersOwnedValueAfterBorrowedUse );
    ( "returned aggregate transfers owned value across branches",
      CleanupTests.testReturnedAggregateTransfersOwnedValueAcrossBranches );
    ( "aggregate transfer is local to the returning branch",
      CleanupTests.testOnlyTransferringBranchAdoptsOwnedValue );
    ( "returned aggregate balances nested owned aliases",
      CleanupTests.testReturnedAggregateBalancesNestedOwnedAliases );
    ( "returned aggregate does not transfer duplicated aliases",
      CleanupTests.testReturnedAggregateDoesNotTransferDuplicatedAliases );
    ( "static string binding skips no-op RC traffic",
      CleanupTests.testStaticStringBindingSkipsNoOpRcTraffic );
    ( "known empty-list binding skips no-op RC traffic",
      CleanupTests.testKnownEmptyListBindingSkipsNoOpRcTraffic );
    ( "aggregate skips retains for known non-RC sentinels",
      CleanupTests.testAggregateSkipsRetainsForKnownNonRcSentinels );
    ( "non-self tailcall does not keep dec after tailcall",
      CleanupTests.testNonSelfTailCallDoesNotLeaveDecAfterTailCall );
    ( "alias return materializes ownership even for borrowed-return function",
      CleanupTests
      .testAliasReturnMaterializesOwnershipEvenIfFunctionMarkedBorrowed );
    ( "record reuse retains replacement before releasing old child",
      CleanupTests.testRecordReuseRetainsReplacementBeforeReleasingOldChild );
    ( "composite record reuse carries recursive release plan",
      CleanupTests.testCompositeRecordReuseCarriesRecursiveReleasePlan );
    ( "nested record reuse carries recursive release plan",
      CleanupTests.testNestedRecordReuseCarriesRecursiveReleasePlan );
    ( "boxed sum reuse releases source variant before overwrite",
      CleanupTests.testBoxedSumReuseReleasesSourceVariantBeforeOverwrite );
    ( "recursive record reuse carries typed back-edge release plan",
      CleanupTests.testRecursiveRecordReuseCarriesTypedBackEdgeReleasePlan );
    ( "recursive boxed sum reuse carries typed back-edge release plan",
      CleanupTests.testRecursiveBoxedSumReuseCarriesTypedBackEdgeReleasePlan );
    ( "borrowed projection from parameter self-recursive call stays borrowed",
      TransferTests
      .testBorrowedProjectionFromParameterSelfRecursiveCallStaysBorrowed );
    ( "map helper closure source to value keeps source borrowed",
      TransferTests.testMapHelperClosureSourceToValueKeepsSourceBorrowed );
    ( "closure pushBack retains immediate closure-call result",
      TransferTests.testClosurePushBackRetainsImmediateClosureCallResult );
    ( "borrowed call materializes owned local",
      CallTests.testBorrowedCallMaterializesOwnedLocal );
    ( "returned borrowed call materializes ownership",
      CallTests.testReturnedBorrowedCallMaterializesOwnership );
    ( "call returning closure gets auto-dec after use",
      CallTests.testCallReturningClosureGetsAutoDecAfterUse );
    ( "closure call returning closure gets auto-dec after use",
      CallTests.testClosureCallReturningClosureGetsAutoDecAfterUse );
    ( "pure enum binding does not get automatic dec",
      CallTests.testPureEnumBindingDoesNotGetAutomaticDec );
    ( "generic pure enum binding does not get automatic dec",
      CallTests.testGenericPureEnumBindingDoesNotGetAutomaticDec );
    ( "program RC fresh temps follow existing program temps",
      CallTests.testProgramRcFreshTempsFollowExistingProgramTemps );
    ( "program RC rejects drifted ownership contracts",
      CallTests.testProgramRcRejectsDriftedOwnershipContract );
    ( "bare sum type refs are canonicalized for RC source types",
      CallTests.testBareSumTypeRefsAreCanonicalizedForRcSourceTypes );
  ]
