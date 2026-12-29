(* Exercise syntax reduction with deterministic outcomes for each candidate. *)
open Dark_compiler

let ( let* ) = Result.bind

let minimizeMismatch () =
  let source = {|let unused = "hé🚀" in 42s64|} in
  let mismatch = Oracle.ResultMismatch ("0", "42") in
  let check candidate =
    if Text.contains candidate "42s64" then mismatch else Oracle.Passed
  in
  let* reduced, outcome, _, _ = Reducer.minimize check source in
  if
    Text.contains reduced "unused"
    || check reduced <> mismatch
    || outcome <> mismatch
  then
    Error
      (Printf.sprintf "Expected only the mismatching expression, got %S" reduced)
  else Ok ()

let preserveRejection () =
  let source =
    "let bad (input: Int64) : Bool = input\nif true then 4s64 + 1s64 else 99s64"
  in
  let rejected = Oracle.CompilerRejected ("0", "expected Bool") in
  (* Dropping the declaration still fails, but for a different reason. *)
  let check candidate =
    if Text.contains candidate "let bad" then rejected
    else Oracle.ResultMismatch ("0", "5")
  in
  let* reduced, outcome, _, _ = Reducer.minimize check source in
  if String.length reduced >= String.length source then Error "No reduction"
  else if outcome <> rejected || check reduced <> rejected then
    Error (Printf.sprintf "Lost the compiler rejection in %S" reduced)
  else Ok ()

let tests =
  [
    ( "remove an unused Unicode binding while preserving a mismatch",
      minimizeMismatch );
    ("a result mismatch cannot replace a compiler rejection", preserveRejection);
  ]
