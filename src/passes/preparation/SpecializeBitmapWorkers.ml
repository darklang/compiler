(* SpecializeBitmapWorkers.ml - Pack private, linearly threaded Bool lists. *)
[@@@warning "-4"]

module C = CheckedAST
module F = FunctionIdMap
module N = NonEmptyList
module B = ClosureAnalysis.BindingSet
module S = SpecializationIdentity.FunctionSet

let ( let* ) = Option.bind
let flagsType = AST.TList AST.TBool
let pointer = C.checkedType AST.TInternalRawPtr
let scalar = function AST.TInt64 | AST.TBool -> true | _ -> false

let splitLast args =
  let rec split rev last = function
    | [] -> (List.rev rev, last)
    | x :: xs -> split (last :: rev) x xs
  in
  split [] args.N.head args.N.tail

let call id args = C.Call (id, N.fromList args)

(* Only scalar operands can accompany the buffer. In particular a comparison
   must never observe any list binding, even one superseded by a setAt. *)
let rec simple lists = function
  | C.Local id -> not (B.mem id lists)
  | C.Int64Literal _ | C.BoolLiteral _ -> true
  | C.BinOp (_, x, y) -> simple lists x && simple lists y
  | C.UnaryOp (_, x) -> simple lists x
  | _ -> false

let workerName (f : C.functionDef) = f.C.name ^ "$bitmap"
let workerId f = AST.generatedFunctionId (workerName f)

(* This exact, unguarded match lets the checked store branch directly. No
   Result or list alias survives the match, including on the error edge. *)
let setArms cases =
  let arm (case : C.matchCase) =
    match (case.C.guard, N.toList case.C.patterns) with
    | None, [ C.PConstructor (id, [ pattern ]) ] ->
        Some (AST.qualifiedConstructorName id, pattern, case.C.body)
    | _ -> None
  in
  match List.map arm (N.toList cases) with
  | [
   Some ("Darklang.Stdlib.Result.Result.Ok", C.PVariable updated, yes);
   Some ("Darklang.Stdlib.Result.Result.Error", C.PWildcard, no);
  ] ->
      Some (updated, yes, no)
  | _ -> None

let specialize symbols definitions =
  let named id name =
    C.functionName id symbols = Some ("Darklang.Stdlib.List." ^ name)
  in
  let kernel name =
    C.tryFindFunctionId ("Darklang.Stdlib.List.__" ^ name) symbols
  in
  (* An owner is either the current version of the list or absent after a
     consuming call. A worker returning a list always returns that same buffer.
     The original functions keep their signatures for all other callers. *)
  let rec worker active clones target =
    let* f = F.tryFind target (Lazy.force definitions) in
    let params, (flags, typ) = splitLast f.C.params in
    let result = C.functionReturnType f in
    if
      C.semanticType typ <> flagsType
      || (not (List.for_all (fun (_, t) -> scalar (C.semanticType t)) params))
      || not (scalar result || result = flagsType)
    then None
    else if S.mem target active || F.containsKey target clones then
      Some (workerId f, clones)
    else
      let* body, clones =
        tail (S.add target active) clones (B.singleton flags) (Some flags)
          f.C.body
      in
      let returnType = if result = flagsType then pointer else f.C.returnType in
      let clone =
        {
          f with
          C.id = workerId f;
          name = workerName f;
          (* Generated direct calls use the clone's own ID for recursion. The
             source member describes a different signature and binding. *)
          recursion = None;
          params = N.fromList (params @ [ (flags, pointer) ]);
          returnType;
          bodyType = returnType;
          body;
        }
      in
      Some (clone.C.id, F.add target clone clones)
  and transfer active clones lists owner = function
    | C.Local id as local when owner = Some id -> Some (local, clones)
    | C.Call (target, args) ->
        let prefix, last = splitLast args in
        if not (List.for_all (simple lists) prefix) then None
        else
          let* buffer, clones = transfer active clones lists owner last in
          let* target, clones = worker active clones target in
          Some (call target (prefix @ [ buffer ]), clones)
    | _ -> None
  and tail active clones lists owner expr =
    let recur clones = tail active clones lists owner in
    match expr with
    | C.If (test, yes, no) when simple lists test ->
        let* yes, clones = recur clones yes in
        let* no, clones = recur clones no in
        Some (C.If (test, yes, no), clones)
    | C.Match (C.Call (id, { N.head = buffer; tail = [ index ] }), cases)
      when named id "getAt_bool" && simple lists index ->
        let* get = kernel "bitmapGetAt" in
        let* input, clones = transfer active clones lists owner buffer in
        (* A nested worker may have changed the old list before the read. *)
        let after = match buffer with C.Local _ -> owner | _ -> None in
        let rec arms clones acc = function
          | [] ->
              Some
                ( C.Match (call get [ input; index ], N.fromList (List.rev acc)),
                  clones )
          | (arm : C.matchCase) :: rest when Option.is_none arm.C.guard ->
              let* body, clones = tail active clones lists after arm.C.body in
              arms clones ({ arm with C.body } :: acc) rest
          | _ -> None
        in
        arms clones [] (N.toList cases)
    | C.Match
        ( C.Call (id, { N.head = C.Local source; tail = [ index; value ] }),
          cases )
      when named id "setAt_bool" && owner = Some source && simple lists index
           && simple lists value ->
        let* updated, yes, no = setArms cases in
        let* set = kernel "bitmapTrySet" in
        let* yes, clones =
          tail active clones (B.add updated lists) (Some updated) yes
        in
        let* no, clones = recur clones no in
        let yes = C.Let (C.LPVariable updated, C.Local source, yes) in
        Some (C.If (call set [ C.Local source; index; value ], yes, no), clones)
    | C.Call (id, { N.head = C.StringLiteral _; tail = [] })
      when C.functionName id symbols = Some "Builtin.crash" ->
        Some (expr, clones)
    | C.RuntimeError _ -> Some (expr, clones)
    | _ when simple lists expr -> Some (expr, clones)
    | _ -> transfer active clones lists owner expr
  in
  fun symbols clones (f : C.functionDef) ->
    match f.C.body with
    | C.Call (target, args) when scalar (C.functionReturnType f) -> (
        let prefix, last = splitLast args in
        match last with
        | C.Call (repeat, inputs)
          when named repeat "repeat_bool"
               && List.for_all
                    (function
                      | C.Int64Literal _ | C.BoolLiteral _ | C.Local _ -> true
                      | _ -> false)
                    prefix ->
            let* allocate = kernel "bitmapRepeat" in
            let* release = kernel "arrayRelease" in
            let* target, clones = worker S.empty clones target in
            let buffer, symbols = C.allocateBinding "__bitmap" symbols in
            let result, symbols = C.allocateBinding "__result" symbols in
            let body =
              C.Let
                ( C.LPVariable buffer,
                  C.Call (allocate, inputs),
                  C.Let
                    ( C.LPVariable result,
                      call target (prefix @ [ C.Local buffer ]),
                      C.Sequence
                        (call release [ C.Local buffer ], C.Local result) ) )
            in
            Some (symbols, clones, { f with C.body })
        | _ -> None)
    | _ -> None

let run program =
  let symbols, tops = C.viewProgram program in
  let definitions =
    lazy
      (List.fold_left
         (fun defs -> function
           | C.FunctionDef f -> F.add f.C.id f defs | _ -> defs)
         F.empty tops)
  in
  let rewrite = specialize symbols definitions in
  let visit (symbols, clones, results) top =
    match top with
    | C.FunctionDef ({ C.body = C.Call _; _ } as f) -> (
        match rewrite symbols clones f with
        | Some (symbols, clones, f) ->
            (symbols, clones, C.FunctionDef f :: results)
        | None -> (symbols, clones, top :: results))
    | _ -> (symbols, clones, top :: results)
  in
  let symbols, clones, results =
    List.fold_left visit (symbols, F.empty, []) tops
  in
  if F.isEmpty clones then program
  else
    let symbols, extra =
      F.fold
        (fun (symbols, acc) _ (f : C.functionDef) ->
          ( C.registerGeneratedFunction f.C.name f.C.id symbols,
            C.FunctionDef f :: acc ))
        (symbols, []) clones
    in
    C.programFromCheckedParts (symbols, List.rev_append results extra)
