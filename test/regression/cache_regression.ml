(* cache_regression.ml - Check typed memo lookup costs, collisions and lifetime. *)
[@@@warning "-42"]

open Dark_compiler
module Memo = CompilationMemo
module C = CompilationCacheIdentity

let require condition message = if not condition then failwith message

let () =
  let table = Memo.create ~hash:(fun (id, _) -> id mod 128) ~equal:( = ) in
  let generated = ref 0 in
  let get id option =
    Memo.getOrCompute table (id, option) (fun () ->
        incr generated;
        if option then -id else id)
  in
  Gc.full_major ();
  let before = Gc.allocated_bytes () in
  for _ = 1 to 2 do
    for i = 1 to 4096 do
      require (get i false = i) "Hash collision changed the result"
    done
  done;
  let allocated = Gc.allocated_bytes () -. before in
  require (allocated < 10e6) "Memo lookup allocated quadratically";
  require
    (!generated = 4096
    && Memo.count table = 4096
    && Memo.hits table = 4096
    && Memo.misses table = 4096)
    "Incorrect reuse counts";
  require (get 1 true = -1) "Option change reused an incompatible value";
  Memo.dispose table;
  ignore (get 1 true);
  ignore (get 1 true);
  require
    (!generated = 4099 && Memo.count table = 0)
    "Disposed table retained values";
  let summary f =
    {
      C.unknownSummary with
      C.constantReturn = Some (AST.TFloat64, MIR.FloatSymbol f);
    }
  in
  require
    (not (C.functionSummaryEquals (summary 0.) (summary (-0.))))
    "Constant-return facts conflated the two floating-point zeros";
  require
    (C.functionSummaryEquals (summary nan) (summary nan))
    "Constant-return facts failed to recognize identical NaN bits"
