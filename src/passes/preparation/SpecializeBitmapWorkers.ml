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

(* Keep the original argument order even when consecutive workers put the
   owner in different positions. Every sibling must be independent of it. *)
let focus other args =
  let rec find rev = function
    | [] -> None
    | x :: xs when other x -> find (x :: rev) xs
    | x :: xs when List.for_all other xs ->
        Some (x, fun replacement -> List.rev_append rev (replacement :: xs))
    | _ -> None
  in
  find [] (N.toList args)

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
      Some ("Darklang.Stdlib.Result.Result.Error", C.PWildcard, no);
      Some ("Darklang.Stdlib.Result.Result.Ok", C.PVariable updated, yes);
    ]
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
  (* A scalar guard helper may observe its arguments, never the owner's
     storage. Keep the call intact so exceptions and argument order survive. *)
  let guard lists = function
    | C.Call (target, args) when List.for_all (simple lists) (N.toList args)
      -> (
        match F.tryFind target (Lazy.force definitions) with
        | Some f ->
            C.functionReturnType f = AST.TBool
            && List.for_all
                 (fun (_, typ) -> scalar (C.semanticType typ))
                 (N.toList f.C.params)
        | None -> false)
    | test -> simple lists test
  in
  (* An owner is either the current version of the list or absent after a
     consuming call. A worker returning a list always returns that same buffer.
     The original functions keep their signatures for all other callers. *)
  let rec worker active clones target =
    let* f = F.tryFind target (Lazy.force definitions) in
    let* (flags, typ), params =
      focus (fun (_, typ) -> scalar (C.semanticType typ)) f.C.params
    in
    let result = C.functionReturnType f in
    if
      C.semanticType typ <> flagsType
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
          params = N.fromList (params (flags, pointer));
          returnType;
          bodyType = returnType;
          body;
        }
      in
      Some (clone.C.id, F.add target clone clones)
  and transfer active clones lists owner = function
    | C.Local id as local when owner = Some id -> Some (local, clones)
    | C.Call (target, args) ->
        let* input, rebuild = focus (simple lists) args in
        let* buffer, clones = transfer active clones lists owner input in
        let* target, clones = worker active clones target in
        Some (call target (rebuild buffer), clones)
    | _ -> None
  and tail active clones lists owner expr =
    let recur clones = tail active clones lists owner in
    match expr with
    | C.Let ((C.LPVariable id as pattern), value, body) ->
        let* value, lists, owner, clones =
          if simple lists value then Some (value, lists, owner, clones)
          else
            let* () =
              match value with
              | C.Local _ -> Some ()
              | C.Call (target, _) ->
                  let* f = F.tryFind target (Lazy.force definitions) in
                  if C.functionReturnType f = flagsType then Some () else None
              | _ -> None
            in
            let* value, clones = transfer active clones lists owner value in
            Some (value, B.add id lists, Some id, clones)
        in
        let* body, clones = tail active clones lists owner body in
        Some (C.Let (pattern, value, body), clones)
    | C.If (test, yes, no) when guard lists test ->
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
  let allocation symbols clones expr =
    let* buffer, inputs, continuation, symbols =
      match expr with
      | C.Let (C.LPVariable id, C.Call (repeat, inputs), body)
        when named repeat "repeat_bool" ->
          Some (id, inputs, body, symbols)
      | C.Call (target, args) -> (
          (* Hoisting allocation across a literal or binding cannot change
             evaluation order. Leave other argument expressions in place. *)
          let* input, rebuild =
            focus
              (function
                | C.Int64Literal _ | C.BoolLiteral _ | C.Local _ -> true
                | _ -> false)
              args
          in
          match input with
          | C.Call (repeat, inputs) when named repeat "repeat_bool" ->
              let buffer, symbols = C.allocateBinding "__bitmap" symbols in
              Some
                (buffer, inputs, call target (rebuild (C.Local buffer)), symbols)
          | _ -> None)
      | _ -> None
    in
    let* allocate = kernel "bitmapRepeat" in
    let* release = kernel "arrayRelease" in
    let* continuation, clones =
      tail S.empty clones (B.singleton buffer) (Some buffer) continuation
    in
    let result, symbols = C.allocateBinding "__result" symbols in
    let body =
      C.Let
        ( C.LPVariable buffer,
          C.Call (allocate, inputs),
          C.Let
            ( C.LPVariable result,
              continuation,
              C.Sequence (call release [ C.Local buffer ], C.Local result) ) )
    in
    Some (symbols, clones, body)
  in
  (* Retain preceding bindings at their original evaluation points. Only
     the suffix starting at the allocation owns and releases the buffer. *)
  let rec specializeBody symbols clones expr =
    match expr with
    | C.Let (pattern, value, next) when simple B.empty value ->
        let* symbols, clones, next = specializeBody symbols clones next in
        Some (symbols, clones, C.Let (pattern, value, next))
    | _ -> allocation symbols clones expr
  in
  fun symbols clones (f : C.functionDef) ->
    let* symbols, clones, body = specializeBody symbols clones f.C.body in
    Some (symbols, clones, { f with C.body })

let run program =
  let initialSymbols, tops = C.viewProgram program in
  let definitions =
    lazy
      (List.fold_left
         (fun defs -> function
           | C.FunctionDef f -> F.add f.C.id f defs | _ -> defs)
         F.empty tops)
  in
  let rewrite = specialize initialSymbols definitions in
  let visit (symbols, clones, results) top =
    match top with
    | C.FunctionDef f when scalar (C.functionReturnType f) -> (
        match rewrite symbols clones f with
        | Some (symbols, clones, f) ->
            (symbols, clones, C.FunctionDef f :: results)
        | None -> (symbols, clones, top :: results))
    | _ -> (symbols, clones, top :: results)
  in
  let symbols, clones, results =
    List.fold_left visit (initialSymbols, F.empty, []) tops
  in
  if symbols == initialSymbols then program
  else
    let symbols, extra =
      F.fold
        (fun (symbols, acc) _ (f : C.functionDef) ->
          ( C.registerGeneratedFunction f.C.name f.C.id symbols,
            C.FunctionDef f :: acc ))
        (symbols, []) clones
    in
    C.programFromCheckedParts (symbols, List.rev_append results extra)
