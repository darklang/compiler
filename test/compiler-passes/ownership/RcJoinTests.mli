(* RcJoinTests.mli - Verify SSA join construction and branch cleanup. *)
val testJumpToMissingContinuation : unit -> (unit, string) result
val testJoinCleanupPaths : unit -> (unit, string) result
val testConsumingCalls : unit -> (unit, string) result
val testParallelTransfers : unit -> (unit, string) result
val testProjectedLoans : unit -> (unit, string) result
