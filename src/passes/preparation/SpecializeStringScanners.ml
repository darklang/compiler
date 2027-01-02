(* SpecializeStringScanners.ml - Consume String.toList through a grapheme cursor. *)
[@@@warning "-4"]

module C = CheckedAST
module N = NonEmptyList
module B = ClosureAnalysis.BindingSet
module F = FunctionIdMap
module S = SpecializationIdentity.FunctionSet

let ( let* ) = Option.bind
let call target args = C.Call (target, N.fromList args)
let bind id value body = C.Let (C.LPVariable id, value, body)
let one = C.Int64Literal 1L
let succ i = C.BinOp (AST.Add, i, one)
let eq x y = C.BinOp (AST.Eq, x, y)
let both a b = C.If (a, b, C.BoolLiteral false)

let independent ids expr =
  B.disjoint ids (ClosureAnalysis.freeVars expr B.empty)

(* A scanner may match the input alone or pair it with a state parameter.
   Reading locals is inert, so removing the pair cannot reorder effects. *)
let subject (f : C.functionDef) =
  let params = N.toList f.C.params in
  let chars id =
    List.find_index
      (fun (p, t) -> p = id && C.semanticType t = AST.TList AST.TChar)
      params
  in
  match f.C.body with
  | C.Match (C.Local input, cases) ->
      let* position = chars input in
      Some (input, position, None, (fun p -> Some (C.PWildcard, p)), cases)
  | C.Match
      ( C.TupleLiteral { C.first = C.Local a; second = C.Local b; rest = [] },
        cases )
    when a <> b -> (
      let pair reverse = function
        | C.PTuple [ x; y ] -> Some (if reverse then (y, x) else (x, y))
        | _ -> None
      in
      match chars b with
      | Some pos -> Some (b, pos, Some a, pair false, cases)
      | None ->
          let* pos = chars a in
          Some (a, pos, Some b, pair true, cases))
  | _ -> None

let rec alternatives = function
  | C.POr ps -> List.concat_map alternatives (N.toList ps)
  | p -> [ p ]

let rec prefix acc = function
  | C.PListCons (heads, tail) -> prefix (List.rev_append heads acc) tail
  | (C.PVariable _ | C.PWildcard) as tail -> Some (List.rev acc, tail)
  | _ -> None

let sameState earlier later =
  match (earlier, later) with
  | C.PConstructor (a, xs), C.PConstructor (b, ys) when a = b ->
      (* A later arm can bind a field that the earlier arm ignores. No
         payload test or existing binding may move to another alternative. *)
      List.equal
        (fun x y ->
          x = y
          || x = C.PWildcard
             && match y with C.PVariable _ -> true | _ -> false)
        xs ys
  | _ -> earlier = later

(* Merge adjacent tests on the same state only if the last row covers
   that state unconditionally. Keeping the original order matters for guards. *)
let group rows =
  let merge (pat, condition, body) rest =
    match rest with
    | ({ C.patterns = { N.head = next; tail = [] }; guard = None; body = no } as
       row)
      :: more
      when sameState pat next ->
        let body =
          match condition with
          | None -> body
          | Some test -> C.If (test, body, no)
        in
        { row with C.body } :: more
    | _ -> { C.patterns = N.singleton pat; guard = condition; body } :: rest
  in
  List.fold_right merge rows []

let specialize symbols (f : C.functionDef) =
  let* input, position, state, split, cases = subject f in
  (* Keep guards inside the end-of-input branch, in source order. Only
     consume a prefix of empty patterns with an unconditional fallback. *)
  let rec finishInput (case : C.matchCase) rest =
    match case.C.patterns with
    | { N.head = p; tail = [] } -> (
        match split p with
        | Some (C.PWildcard, C.PList []) -> (
            match (case.C.guard, rest) with
            | None, _ -> Some (case.C.body, rest)
            | Some guard, next :: more ->
                let* fallback, remaining = finishInput next more in
                Some (C.If (guard, case.C.body, fallback), remaining)
            | Some _, [] -> None)
        | _ -> None)
    | _ -> None
  in
  let* empty, nonempty = finishInput cases.N.head cases.N.tail in
  let kernel name =
    C.tryFindFunctionId ("Darklang.Stdlib.String.__" ^ name) symbols
  in
  let* size = kernel "byteLength" in
  let* read = kernel "byteAtUnchecked" in
  let* finish = kernel "clusterEnd" in
  let* single = kernel "singleByteCluster" in
  let* slice = kernel "byteSlice" in
  let* asChar = kernel "asChar" in
  let name = f.C.name ^ "$stringCursor" in
  let id = AST.generatedFunctionId name in
  let text, symbols = C.allocateBinding "__text" symbols in
  let offset, symbols = C.allocateBinding "__offset" symbols in
  let length, symbols = C.allocateBinding "__length" symbols in
  let after, symbols = C.allocateBinding "__after" symbols in
  let first, symbols = C.allocateBinding "__first" symbols in
  let s = C.Local text and i = C.Local offset and n = C.Local length in
  let j = C.Local after in
  let advance x = call finish [ s; x; n ] in
  let byte x = call read [ s; x ] in
  let literal c = C.Int64Literal (Int64.of_int (Char.code c.[0])) in
  let rewrite (case : C.matchCase) p =
    let* pat, list = split p in
    let* heads, tail = prefix [] list in
    let* head, look =
      match heads with
      | [ a ] -> Some (a, None)
      | [ a; b ] -> Some (a, Some b)
      | _ -> None
    in
    let* test, wrap =
      match head with
      | C.PChar c when String.length c = 1 ->
          Some (Some (eq (C.Local first) (literal c)), Fun.id)
      | C.PWildcard -> Some (None, Fun.id)
      | C.PVariable x
        when Option.for_all (independent (B.singleton x)) case.C.guard ->
          Some (None, bind x (call asChar [ call slice [ s; i; j ] ]))
      | _ -> None
    in
    (* Probe the second cluster only on a matching first byte. Never read
       past the string or consume half a CRLF or combining sequence. *)
    let more = C.BinOp (AST.Lt, j, n) in
    let* check, next =
      match look with
      | None -> Some (None, j)
      | Some C.PWildcard -> Some (Some more, advance j)
      | Some (C.PChar c) when String.length c = 1 ->
          Some
            ( Some
                (both more
                   (both (eq (byte j) (literal c)) (eq (advance j) (succ j)))),
              succ j )
      | _ -> None
    in
    let condition =
      List.fold_right
        (fun test rest ->
          Some (match rest with None -> test | Some b -> both test b))
        (List.filter_map Fun.id [ test; check ])
        case.C.guard
    in
    let body =
      match (case.C.body, tail) with
      | C.Call (target, args), C.PVariable suffix
        when target = f.C.id
             && List.nth_opt (N.toList args) position = Some (C.Local suffix) ->
          let args =
            List.mapi
              (fun pos x -> if pos = position then s else x)
              (N.toList args)
          in
          call id (args @ [ next ])
      | _ -> case.C.body
    in
    let tails = B.of_list (C.patternBindings tail) in
    if independent tails body && Option.for_all (independent tails) condition
    then Some (pat, condition, wrap body)
    else None
  in
  let rec collect rows = function
    | [] -> Some (group (List.rev rows))
    | (case : C.matchCase) :: rest ->
        let pats = List.concat_map alternatives (N.toList case.C.patterns) in
        let rec loop rows = function
          | [] -> collect rows rest
          | p :: ps ->
              let* row = rewrite case p in
              loop (row :: rows) ps
        in
        if List.length pats > 1 && Option.is_some case.C.guard then None
        else loop rows pats
  in
  let* rows = collect [] nonempty in
  let* step =
    match (state, rows) with
    | None, [ { C.guard = None; body; _ } ] -> Some body
    | Some mode, _ :: _ -> Some (C.Match (C.Local mode, N.fromList rows))
    | _ -> None
  in
  (* Only single-byte graphemes can match a one-byte literal. Bound Char
     values are materialized from the complete cluster on the selected arm. *)
  let code = call single [ s; i; j ] in
  let body =
    bind length (call size [ s ])
      (C.If (eq i n, empty, bind after (advance i) (bind first code step)))
  in
  let deps = SpecializationIdentity.directDependencies body in
  if
    S.mem f.C.id deps
    || (not (S.mem id deps))
    || not (independent (B.singleton input) body)
  then None
  else
    let params =
      N.toList f.C.params
      |> List.mapi (fun pos p ->
          if position = pos then (text, C.checkedType AST.TString) else p)
    in
    let params = N.fromList (params @ [ (offset, C.checkedType AST.TInt64) ]) in
    let worker = { f with C.id; name; params; recursion = None; body } in
    Some (symbols, position, worker)

(* Keep the original function for list callers, closures and escaped tails.
   Replace the conversion in its argument slot so every input is still
   evaluated exactly once in source order. *)
let run ~calledFunctions program =
  let symbols, tops = C.viewProgram program in
  let visit ((symbols, workers) as acc) = function
    | C.FunctionDef ({ C.body = C.Match _; typeParams = []; _ } as f) -> (
        match specialize symbols f with
        | None -> acc
        | Some (symbols, pos, worker) ->
            (symbols, F.add f.C.id (pos, worker) workers))
    | _ -> acc
  in
  let symbols, workers = List.fold_left visit (symbols, F.empty) tops in
  if F.isEmpty workers then program
  else
    let rewrite original target args =
      match F.tryFind target workers with
      | None -> original
      | Some (pos, (worker : C.functionDef)) -> (
          let xs = N.toList args in
          match List.nth_opt xs pos with
          | Some (C.Call (convert, { N.head = text; tail = [] }))
            when C.functionName convert symbols
                 = Some "Darklang.Stdlib.String.toList" ->
              let values =
                List.mapi (fun n x -> if n = pos then text else x) xs
              in
              call worker.C.id (values @ [ C.Int64Literal 0L ])
          | _ -> original)
    in
    let transform body =
      let visit () expr =
        let result =
          match expr with
          | C.Call (target, args) -> rewrite expr target args
          | C.Let
              ( C.LPVariable id,
                (C.Call (convert, _) as value),
                (C.Call (target, _) as body) )
            when F.containsKey target workers
                 && C.functionName convert symbols
                    = Some "Darklang.Stdlib.String.toList" -> (
              match CheckedExpressionMap.inlineArgument id value body with
              | Some (C.Call (_, args)) -> rewrite expr target args
              | _ -> expr)
          | _ -> expr
        in
        (result, ())
      in
      fst (CheckedExpressionMap.mapExpr visit () body)
    in
    (* Only emit a cursor when a direct conversion was actually consumed.
       A function used exclusively on real lists needs no second copy. *)
    let visit used top =
      let apply body rebuild =
        if
          List.exists
            (fun id -> F.containsKey id workers)
            (calledFunctions body [])
        then
          let body = transform body in
          ( S.union used (SpecializationIdentity.directDependencies body),
            rebuild body )
        else (used, top)
      in
      match top with
      | C.FunctionDef f ->
          apply f.C.body (fun body -> C.FunctionDef { f with C.body })
      | C.ValueDef v ->
          apply v.C.body (fun body -> C.ValueDef { v with C.body })
      | C.Expression e -> apply e (fun body -> C.Expression body)
      | C.TypeDef _ -> (used, top)
    in
    let used, rewritten = List.fold_left_map visit S.empty tops in
    let symbols, extra =
      F.fold
        (fun ((symbols, acc) as result) _ (_, (f : C.functionDef)) ->
          if S.mem f.C.id used then
            ( C.registerGeneratedFunction f.C.name f.C.id symbols,
              C.FunctionDef f :: acc )
          else result)
        (symbols, []) workers
    in
    if extra = [] then program
    else C.programFromCheckedParts (symbols, rewritten @ extra)
