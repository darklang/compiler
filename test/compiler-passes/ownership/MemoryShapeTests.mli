(* MemoryShapeTests.mli - Verify memory shapes and stable recursive release plans. *)
type testResult = (unit, string) result

val tests : (string * (unit -> testResult)) list
