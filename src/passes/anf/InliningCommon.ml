(*
   The SSA inliner uses these source-level facts before cloning typed blocks.
*)
(* InliningCommon.ml - Call eligibility, external candidate analysis, and ANF renaming. *)
[@@@warning "-4-42"]

open ANF
module F = FunctionIdMap
module FS = SpecializationIdentity.FunctionSet

module TempMap = Map.Make (struct
  type t = tempId

  let compare (TempId first) (TempId second) = Int.compare first second
end)

(*
   Inlining configuration
   Maximum function body size (in TempIds) to inline
   Maximum depth of nested inlining
   Maximum external stdlib wrapper calls to inline in one caller body
   Maximum statically proven recursive-loop iterations to expand
   Maximum primitive bindings introduced by one bounded-loop expansion
   Maximum body size for a tuple-return call whose every element is projected immediately
   Maximum projected-tuple calls expanded in one caller
*)
type inliningConfig = {
  maxFunctionSize : int;
  maxInlineDepth : int;
  maxExternalInlineSites : int;
  maxBoundedLoopIterations : int;
  maxBoundedLoopExpansion : int;
  maxProjectedTupleInlineSize : int;
  maxProjectedTupleInlineSites : int;
}

(*
   Default inlining configuration
*)
let defaultConfig =
  {
    maxFunctionSize = 20;
    maxInlineDepth = 3;
    maxExternalInlineSites = 8;
    maxBoundedLoopIterations = 8;
    maxBoundedLoopExpansion = 48;
    maxProjectedTupleInlineSize = 64;
    maxProjectedTupleInlineSites = 12;
  }

(*
   Mutual Recursion Detection via SCC (Strongly Connected Components)
   Uses Kosaraju's algorithm to find SCCs in the call graph
   Build reverse call graph: Map<callee, Set<callers>>
*)
let buildReverseCallGraph graph =
  F.fold
    (fun acc caller callees ->
      FS.fold
        (fun callee acc ->
          let existing =
            Option.value (F.tryFind callee acc) ~default:FS.empty
          in
          F.add callee (FS.add caller existing) acc)
        callees acc)
    F.empty graph

(*
   DFS to compute finish order (for Kosaraju's algorithm)
*)
let rec dfsFinishOrder graph node visited order =
  if FS.mem node visited then (visited, order)
  else
    let visited = FS.add node visited in
    let neighbors = Option.value (F.tryFind node graph) ~default:FS.empty in
    let visited, order =
      FS.fold
        (fun neighbor (visited, order) ->
          dfsFinishOrder graph neighbor visited order)
        neighbors (visited, order)
    in
    (visited, node :: order)

(*
   DFS to collect SCC members
*)
let rec dfsCollectSCC graph node visited scc =
  if FS.mem node visited then (visited, scc)
  else
    let visited = FS.add node visited in
    let scc = FS.add node scc in
    let neighbors = Option.value (F.tryFind node graph) ~default:FS.empty in
    FS.fold
      (fun neighbor (visited, scc) -> dfsCollectSCC graph neighbor visited scc)
      neighbors (visited, scc)

(*
   Find all SCCs using Kosaraju's algorithm
   Returns list of SCCs, where each SCC is a Set of function names
   Step 1: DFS on original graph to get finish order
   Step 2: DFS on reverse graph in reverse finish order to find SCCs
*)
let findSCCs names graph =
  let reverseGraph = buildReverseCallGraph graph in
  let _, finishOrder =
    FS.fold
      (fun name (visited, order) -> dfsFinishOrder graph name visited order)
      names (FS.empty, [])
  in
  let _, sccs =
    List.fold_left
      (fun (visited, components) name ->
        if FS.mem name visited then (visited, components)
        else
          let visited, scc = dfsCollectSCC reverseGraph name visited FS.empty in
          (visited, scc :: components))
      (FS.empty, []) finishOrder
  in
  sccs

(*
   Phase 2: TempId Renaming - Avoid variable conflicts when inlining
   Rename an atom (substitute TempIds)
   External reference, keep as-is
*)
let renameAtom mapping = function
  | Var tid as atom -> (
      match TempMap.find_opt tid mapping with
      | Some newTid -> Var newTid
      | None -> atom)
  | atom -> atom

(*
   Rename all TempIds in a CExpr
*)
let renameCExpr mapping cexpr =
  let r = renameAtom mapping in
  match cexpr with
  | Atom a -> Atom (r a)
  | TypedAtom (a, t) -> TypedAtom (r a, t)
  | Prim (op, left, right) -> Prim (op, r left, r right)
  | UnaryPrim (op, src) -> UnaryPrim (op, r src)
  | IfValue (cond, thenVal, elseVal) -> IfValue (r cond, r thenVal, r elseVal)
  | Call (name, args) -> Call (name, List.map r args)
  | BorrowedCall (name, args) -> BorrowedCall (name, List.map r args)
  | TailCall (name, args) -> TailCall (name, List.map r args)
  | IndirectCall (func, args) -> IndirectCall (r func, List.map r args)
  | IndirectTailCall (func, args) -> IndirectTailCall (r func, List.map r args)
  | ClosureAlloc (name, captures) -> ClosureAlloc (name, List.map r captures)
  | ClosureCall (closure, args) -> ClosureCall (r closure, List.map r args)
  | ClosureTailCall (closure, args) ->
      ClosureTailCall (r closure, List.map r args)
  | TupleAlloc elems -> TupleAlloc (List.map r elems)
  | TupleGet (tuple, idx) -> TupleGet (r tuple, idx)
  | RecordAlloc (descriptor, fields) ->
      RecordAlloc (descriptor, List.map r fields)
  | RecordGet (descriptor, record, idx) -> RecordGet (descriptor, r record, idx)
  | RecordClone (descriptor, record, fields) ->
      RecordClone (descriptor, r record, List.map r fields)
  | RecordReuse (sourceDescriptor, targetDescriptor, record, fields) ->
      RecordReuse
        (sourceDescriptor, targetDescriptor, r record, List.map r fields)
  | StringConcat (first, second, remaining) ->
      StringConcat (r first, r second, List.map r remaining)
  | CanonicalBufferEq (kind, left, right) ->
      CanonicalBufferEq (kind, r left, r right)
  | RefCountInc (a, size, kind, sourceType) ->
      RefCountInc (r a, size, kind, sourceType)
  | RefCountDec (a, size, kind, sourceType) ->
      RefCountDec (r a, size, kind, sourceType)
  | Print (a, t) -> Print (r a, t)
  | StdoutWrite (a, appendNewline) -> StdoutWrite (r a, appendNewline)
  | FloatSqrt a -> FloatSqrt (r a)
  | FloatAbs a -> FloatAbs (r a)
  | FloatNeg a -> FloatNeg (r a)
  | Int64ToFloat a -> Int64ToFloat (r a)
  | FloatToInt64 a -> FloatToInt64 (r a)
  | FloatToBits a -> FloatToBits (r a)
  | RawAlloc numBytes -> RawAlloc (r numBytes)
  | MappedAlloc numBytes -> MappedAlloc (r numBytes)
  | RawFree ptr -> RawFree (r ptr)
  | RawFreeSized (ptr, size) -> RawFreeSized (r ptr, r size)
  | MappedFree ptr -> MappedFree (r ptr)
  | RawGet (ptr, offset, valueType) -> RawGet (r ptr, r offset, valueType)
  | RawTake (ptr, offset, valueType) -> RawTake (r ptr, r offset, valueType)
  | RawGetByte (ptr, offset) -> RawGetByte (r ptr, r offset)
  | RawWriteWord (ptr, offset, value) -> RawWriteWord (r ptr, r offset, r value)
  | RawWriteByte (ptr, offset, value) -> RawWriteByte (r ptr, r offset, r value)
  | RawSlotInit (ptr, offset, value, valueType) ->
      RawSlotInit (r ptr, r offset, r value, valueType)
  | StringToRawPtr value -> StringToRawPtr (r value)
  | RawPtrToString ptr -> RawPtrToString (r ptr)
  | BlobToRawPtr value -> BlobToRawPtr (r value)
  | RawPtrToBlob ptr -> RawPtrToBlob (r ptr)
  | RawPtrToInt128 ptr -> RawPtrToInt128 (r ptr)
  | RawPtrToUInt128 ptr -> RawPtrToUInt128 (r ptr)
  | DictToRawPtr dict -> DictToRawPtr (r dict)
  | RawPtrToDict (ptr, tag, dictType) -> RawPtrToDict (r ptr, r tag, dictType)
  | ListToRawPtr list -> ListToRawPtr (r list)
  | FixedBlockToRawPtr value -> FixedBlockToRawPtr (r value)
  | RawPtrToList (ptr, tag, listType) -> RawPtrToList (r ptr, r tag, listType)
  | RefCountIncString a -> RefCountIncString (r a)
  | RefCountDecString a -> RefCountDecString (r a)
  | RefCountIncBlob a -> RefCountIncBlob (r a)
  | RefCountDecBlob a -> RefCountDecBlob (r a)
  | RefCountIncInt a -> RefCountIncInt (r a)
  | RefCountDecInt a -> RefCountDecInt (r a)
  | RandomInt64 -> RandomInt64
  | DateTimeNow -> DateTimeNow
  | Sleep delayMs -> Sleep (r delayMs)
  | CliNative (operation, args) -> CliNative (operation, List.map r args)
  | FloatToString a -> FloatToString (r a)
  | RuntimeError message -> RuntimeError message
  | RuntimeErrorString atom -> RuntimeErrorString (r atom)

(*
   Rename all TempIds in an expression, allocating fresh TempIds
   Allocate fresh TempId for this binding
   Rename the CExpr (uses old mapping for references)
   Rename the body (uses new mapping including this binding)
*)
let isSimpleExternalCExpr = function
  | Atom _ | TypedAtom _ | Prim _ | UnaryPrim _ | IfValue _ | TupleGet _
  | StringConcat _ | CanonicalBufferEq _ | FloatSqrt _ | FloatAbs _ | FloatNeg _
  | Int64ToFloat _ | FloatToInt64 _ | FloatToBits _ | FloatToString _ ->
      true
  | _ -> false

let isScalarRawReadExternalCExpr cexpr =
  isSimpleExternalCExpr cexpr
  ||
  match cexpr with
  | RawGet _ | RawGetByte _ | StringToRawPtr _ -> true
  | _ -> false

let isScalarRawReadReturnType = function
  | AST.TInt8 | AST.TInt16 | AST.TInt32 | AST.TInt64 | AST.TInt128 | AST.TInt
  | AST.TUInt8 | AST.TUInt16 | AST.TUInt32 | AST.TUInt64 | AST.TUInt128
  | AST.TBool | AST.TFloat64 | AST.TChar | AST.TDateTime | AST.TUnit ->
      true
  | AST.TString | AST.TBlob | AST.TNever | AST.TInternalRawPtr | AST.TFunction _
  | AST.TTuple _ | AST.TRecord _ | AST.TSum _ | AST.TList _ | AST.TDict _
  | AST.TStream _ | AST.TVar _ | AST.TInferenceVar _ ->
      false
