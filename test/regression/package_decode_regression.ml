(* Package decoding regression checks for how an unreadable expression is named. *)
open Dark_compiler

let expect element expected =
  match
    PackageManager.renderExpr ~resolutionEnv:NameResolution.empty [] "decode"
      element
  with
  | Error error when error = expected -> ()
  | Error error -> Crash.crash ("Package decoding error changed: " ^ error)
  | Ok source -> Crash.crash ("Package decoding accepted: " ^ source)

let () =
  expect
    (`Assoc [ ("EFnName", `List [ `Null; `Null; `Null; `Null; `Null ]) ])
    "can't compile: EFnName has 5 fields; this compiler reads 2–4";
  expect
    (`Assoc [ ("EUnit", `List [ `Null; `Null ]) ])
    "can't compile: EUnit has 2 fields; this compiler reads 1";
  expect
    (`Assoc [ ("ENewThing", `List [ `Null ]) ])
    "can't compile: uses the expression ENewThing, which this compiler does not support";
  print_endline "Package decoding names a changed expression shape"
