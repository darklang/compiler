(* SpecializeStringWalks.ml - Carry positions for a consumed string prefix
   and a reversed, contiguous run of characters within that prefix. *)
[@@@warning "-4"]

module C = CheckedAST
module F = FunctionIdMap
module N = NonEmptyList

let ( let* ) = Option.bind
let chars = AST.TList AST.TChar
let integer n = C.Int64Literal (Int64.of_int n)
let add index = function 0 -> index | n -> C.BinOp (AST.Add, index, integer n)
let call target args = C.Call (target, N.fromList args)
let name (f : C.functionDef) = f.C.name ^ "$stringWalk"
let worker f = AST.generatedFunctionId (name f)
let same x y = AST.compareBindingId x y = 0

let rec map f = function
  | [] -> Some []
  | x :: xs ->
      let* x = f x in
      let* xs = map f xs in
      Some (x :: xs)

(* Consuming n elements licenses only those n prepends in input order.
   A literal pattern also witnesses the value, as in an escaped quote.
   Skipping an element, duplicating one or replacing it loses the proof. *)
let extends symbols acc heads value =
  let rec check heads expr =
    match (heads, expr) with
    | [], C.Local id -> same id acc
    | pat :: rest, C.Call (target, { N.head = prev; tail = [ v ] })
      when C.functionName target symbols
           = Some "Darklang.Stdlib.List.prepend_char" ->
        (match (pat, v) with
          | C.PVariable x, C.Local y -> same x y
          | C.PChar a, C.CharLiteral b -> a = b
          | _ -> false)
        && check rest prev
    | _ -> false
  in
  check (List.rev heads) value

let scanner (f : C.functionDef) =
  match (N.toList f.C.params, f.C.body) with
  | (input, t) :: (acc, u) :: rest, C.Match (C.Local source, cases)
    when same input source
         && C.semanticType t = chars
         && C.semanticType u = chars ->
      Some (input, acc, rest, cases)
  | _ -> None

let specialize definitions symbols clones root =
  let resolve name =
    C.tryFindFunctionId ("Darklang.Stdlib.String." ^ name) symbols
  in
  let* eligible = resolve "__singleByteChars" in
  let* read = resolve "__scanByte" in
  let* slice = resolve "__byteSlice" in
  let* reversed = resolve "__fromReversedChars" in
  let* fromChar = resolve "fromChar" in
  let find id = F.tryFind id definitions in
  let finishes id =
    id = reversed
    ||
    match find id with
    | Some
        {
          C.params = { N.head = arg, _; tail = [] };
          body = C.Call (target, { N.head = C.Local x; tail = [] });
          _;
        } ->
        target = reversed && same x arg
    | _ -> false
  in
  let rec build symbols clones nested f =
    let* input, acc, params, cases = scanner f in
    let pair = AST.TTuple [ AST.TString; chars ] in
    (* A nested worker returns a position in place of its suffix. Never
       reuse that calling convention at a site expecting the actual list. *)
    if
      nested <> (C.functionReturnType f = pair)
      || Option.is_some (C.tryFindFunctionId (name f) symbols)
    then None
    else if F.containsKey f.C.id clones then Some (symbols, clones)
    else
      let source, symbols = C.allocateBinding "__source" symbols in
      let head, symbols = C.allocateBinding "__head" symbols in
      let str = C.Local source
      and pos = C.Local input
      and start = C.Local acc in
      let bytes i j = call slice [ str; i; j ] in
      let byte = function
        | 0 -> C.Local head
        | n -> call read [ str; add pos n ]
      in
      let arm symbols clones heads tail body =
        let after = add pos (List.length heads) in
        let isTail id = tail = Some id in
        let offset id =
          List.find_index
            (function C.PVariable x -> same x id | _ -> false)
            heads
        in
        let ordinary id =
          not
            (same id acc || same id input || isTail id
            || Option.is_some (offset id))
        in
        let run value =
          if value = C.Local acc then Some (bytes start pos)
          else if extends symbols acc heads value then Some (bytes start after)
          else None
        in
        (* Specialize a small consumer of the run at its call site. Only
         substitute locals, and stop at a second consumer boundary. *)
        let rec scalar inline = function
          | C.Local id when ordinary id -> Some (C.Local id)
          | ( C.StringLiteral _ | C.CharLiteral _ | C.Int64Literal _
            | C.BoolLiteral _
            | C.ListLiteral []
            | C.RuntimeError _ ) as e ->
              Some e
          | C.Call (target, { N.head = v; tail = [] }) when finishes target ->
              run v
          | C.Call (target, { N.head = C.Local x; tail = [] })
            when target = fromChar ->
              let* i = offset x in
              Some (bytes (add pos i) (add pos (i + 1)))
          | C.Match
              ( C.Local x,
                {
                  N.head =
                    {
                      C.patterns = { N.head = C.PList []; tail = [] };
                      guard = None;
                      body = empty;
                    };
                  tail =
                    [
                      {
                        C.patterns = { N.head = C.PWildcard; tail = [] };
                        guard = None;
                        body = more;
                      };
                    ];
                } )
            when same x acc ->
              let* empty = scalar inline empty in
              let* more = scalar inline more in
              Some (C.If (C.BinOp (AST.Eq, start, pos), empty, more))
          | C.Call (target, ({ N.head = C.Local x; _ } as args))
            when inline && same x acc ->
              let* helper = find target in
              let rec bind env params args =
                match (params, args) with
                | [], [] -> Some env
                | (p, _) :: ps, (C.Local _ as arg) :: rest ->
                    bind (C.BindingIdMap.add p arg env) ps rest
                | _ -> None
              in
              let* env =
                bind C.BindingIdMap.empty (N.toList helper.C.params)
                  (N.toList args)
              in
              let subst () = function
                | C.Local p as v ->
                    (Option.value (C.BindingIdMap.find_opt p env) ~default:v, ())
                | v -> (v, ())
              in
              scalar false
                (fst (CheckedExpressionMap.mapExpr subst () helper.C.body))
          | C.Call (target, args) ->
              let* args = map (scalar inline) (N.toList args) in
              Some (call target args)
          | _ -> None
        in
        let scalar = scalar true in
        let transfer target cursor word rest =
          let* first =
            if word = C.ListLiteral [] then Some cursor
            else if cursor = after && extends symbols acc heads word then
              Some start
            else
              match (List.rev heads, word) with
              | C.PChar a :: _, C.ListLiteral [ C.CharLiteral b ]
                when a = b && cursor = after ->
                  Some (add pos (List.length heads - 1))
              | _ -> None
          in
          let* args = map scalar rest in
          Some (call target (str :: cursor :: first :: args))
        in
        let rec result symbols clones = function
          | C.Call (target, { N.head = C.Local next; tail = word :: args })
            when target = f.C.id && isTail next ->
              let* e = transfer (worker f) after word args in
              Some (e, symbols, clones)
          | C.TupleLiteral { C.first = text; second = C.Local next; rest = [] }
            when nested && isTail next ->
              let* text = scalar text in
              Some
                ( C.TupleLiteral { C.first = text; second = after; rest = [] },
                  symbols,
                  clones )
          | C.Match (C.Local x, alternatives) ->
              let* i = offset x in
              let pattern = function
                | C.PChar s when String.length s = 1 ->
                    Some (C.PInt64 (Int64.of_int (Char.code s.[0])))
                | C.PWildcard -> Some C.PWildcard
                | _ -> None
              in
              let rec convert symbols clones = function
                | [] -> Some ([], symbols, clones)
                | (case : C.matchCase) :: rest when case.C.guard = None ->
                    let* patterns = map pattern (N.toList case.C.patterns) in
                    let* body, symbols, clones =
                      result symbols clones case.C.body
                    in
                    let* rest, symbols, clones = convert symbols clones rest in
                    let case =
                      { C.patterns = N.fromList patterns; guard = None; body }
                    in
                    Some (case :: rest, symbols, clones)
                | _ -> None
              in
              let* cases, symbols, clones =
                convert symbols clones (N.toList alternatives)
              in
              Some (C.Match (byte i, N.fromList cases), symbols, clones)
          | C.Let
              ( (C.LPTuple (C.LPVariable _, C.LPVariable resume, []) as pat),
                C.Call (target, { N.head = C.Local next; tail = word :: args }),
                C.Call
                  ( again,
                    { N.head = C.Local back; tail = C.ListLiteral [] :: more }
                  ) )
            when (not nested) && isTail next && same resume back
                 && again = f.C.id ->
              let* g = find target in
              let* invoke = transfer (worker g) after word args in
              let* symbols, clones = build symbols clones true g in
              let* more = map scalar more in
              if List.exists (InlineLambdas.varOccursInExpr resume) more then
                None
              else
                let resume = C.Local resume in
                Some
                  ( C.Let
                      ( pat,
                        invoke,
                        call (worker f) (str :: resume :: resume :: more) ),
                    symbols,
                    clones )
          | e
            when (not nested)
                 ||
                 match e with
                 | C.RuntimeError _ -> true
                 | C.Call (id, _) ->
                     C.functionName id symbols = Some "Builtin.crash"
                 | _ -> false ->
              let* e = scalar e in
              Some (e, symbols, clones)
          | _ -> None
        in
        result symbols clones body
      in
      (* Keep source order for overlapping prefixes. The first empty arm and
       the final unrestricted cons arm make the byte sentinel exhaustive. *)
      let cases =
        List.concat_map
          (fun (case : C.matchCase) ->
            List.map (fun pat -> (pat, case)) (N.toList case.C.patterns))
          (N.toList cases)
      in
      let rec chain symbols clones = function
        | (C.PListCons (heads, tail), case) :: rest when case.C.guard = None
          -> (
            let rec prefix rev = function
              | C.PListCons (more, tail) ->
                  prefix (List.rev_append more rev) tail
              | C.PVariable x -> Some (List.rev rev, Some x)
              | C.PWildcard -> Some (List.rev rev, None)
              | _ -> None
            in
            let* heads, tail = prefix (List.rev heads) tail in
            let* yes, symbols, clones =
              arm symbols clones heads tail case.C.body
            in
            let test i = function
              | C.PChar s when String.length s = 1 ->
                  Some (C.BinOp (AST.Eq, byte i, integer (Char.code s.[0])))
              | C.PVariable _ | C.PWildcard ->
                  Some
                    (if i = 0 then C.BoolLiteral true
                     else C.BinOp (AST.Gte, byte i, integer 0))
              | _ -> None
            in
            let* tests =
              map
                (fun (i, pat) -> test i pat)
                (List.mapi (fun i p -> (i, p)) heads)
            in
            match (tests, rest) with
            | [ C.BoolLiteral true ], [] -> Some (yes, symbols, clones)
            | first :: more, _ :: _ ->
                let* no, symbols, clones = chain symbols clones rest in
                let condition =
                  List.fold_left (fun l r -> C.BinOp (AST.And, l, r)) first more
                in
                Some (C.If (condition, yes, no), symbols, clones)
            | _ -> None)
        | _ -> None
      in
      match cases with
      | (C.PList [], case) :: rest when case.C.guard = None ->
          let* empty, symbols, clones =
            arm symbols clones [] None case.C.body
          in
          let* nonempty, symbols, clones = chain symbols clones rest in
          let body =
            C.Let
              ( C.LPVariable head,
                call read [ str; pos ],
                C.If (C.BinOp (AST.Lt, C.Local head, integer 0), empty, nonempty)
              )
          in
          let index = C.checkedType AST.TInt64 in
          let returnType =
            if nested then
              C.checkedType (AST.TTuple [ AST.TString; AST.TInt64 ])
            else f.C.returnType
          in
          let clone =
            {
              f with
              C.id = worker f;
              name = name f;
              recursion = None;
              returnType;
              bodyType = returnType;
              params =
                N.fromList
                  ((source, C.checkedType AST.TString)
                  :: (input, index) :: (acc, index) :: params);
              body;
            }
          in
          Some (symbols, F.add f.C.id clone clones)
      | _ -> None
  in
  let* symbols, clones = build symbols clones false root in
  Some (eligible, symbols, clones)

let run ~mayCall program =
  let symbols, tops = C.viewProgram program in
  let defs =
    lazy
      (List.fold_left
         (fun defs -> function
           | C.FunctionDef f -> F.add f.C.id f defs | _ -> defs)
         F.empty tops)
  in
  let toList = C.tryFindFunctionId "Darklang.Stdlib.String.toList" symbols in
  let visit ((symbols, clones) as state) expr =
    match expr with
    | C.Call
        ( id,
          {
            N.head =
              C.Call (convert, { N.head = C.Local _ as source; tail = [] });
            tail = C.ListLiteral [] :: args;
          } )
      when Some convert = toList -> (
        match F.tryFind id (Lazy.force defs) with
        | Some f -> (
            match specialize (Lazy.force defs) symbols clones f with
            | Some (eligible, symbols, clones) ->
                let scan =
                  call (worker f) (source :: integer 0 :: integer 0 :: args)
                in
                (C.If (call eligible [ source ], scan, expr), (symbols, clones))
            | None -> (expr, state))
        | None -> (expr, state))
    | _ -> (expr, state)
  in
  let candidate id = Some id = toList in
  let top state = function
    | C.FunctionDef f when mayCall f.C.id candidate ->
        let body, state = CheckedExpressionMap.mapExpr visit state f.C.body in
        (state, C.FunctionDef { f with C.body })
    | C.Expression e ->
        let e, state = CheckedExpressionMap.mapExpr visit state e in
        (state, C.Expression e)
    | other -> (state, other)
  in
  if
    Option.is_none toList
    || not
         (List.exists
            (function
              | C.FunctionDef f -> Option.is_some (scanner f) | _ -> false)
            tops)
  then program
  else
    let (symbols, clones), tops =
      List.fold_left_map top (symbols, F.empty) tops
    in
    if F.isEmpty clones then program
    else
      let symbols, tops =
        F.fold
          (fun (symbols, tops) _ (f : C.functionDef) ->
            ( C.registerGeneratedFunction f.C.name f.C.id symbols,
              C.FunctionDef f :: tops ))
          (symbols, tops) clones
      in
      C.programFromCheckedParts (symbols, tops)
