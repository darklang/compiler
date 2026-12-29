(* RcValueFacts.ml - Classify ownership-preserving aliases and borrowed SSA operations. *)
[@@@warning "-4"]

module A = ANF
module TempSet = ANFEffects.TempSet

(*
   Most TypedAtoms only preserve type information for an existing value. A
   RawPtr-to-Stream TypedAtom is different: Stream construction seeds its RC
   word at zero and relies on the first owning use to materialize an edge.
   Following that cast back to the RawPtr would invent ownership that does not
   yet exist and incorrectly remove the required retain.
*)
let tryOwnershipPreservingAliasSource = function
  | A.Atom (A.Var source) -> Some source
  | A.TypedAtom (A.Var _, AST.TStream _) -> None
  | A.TypedAtom (A.Var source, _) | A.RecordReuse (_, _, A.Var source, _) ->
      Some source
  | _ -> None

let isBorrowingExpr = function
  | A.IfValue _ | A.TupleGet _ | A.RecordGet _ | A.RecordReuse _ | A.RawGet _
  | A.StringToRawPtr _ | A.BlobToRawPtr _ | A.DictToRawPtr _ | A.ListToRawPtr _
  | A.FixedBlockToRawPtr _ | A.BorrowedCall _
  | A.Atom (A.Var _)
  | A.TypedAtom (A.Var _, _) ->
      true
  | A.RawTake _ -> false
  | _ -> false
