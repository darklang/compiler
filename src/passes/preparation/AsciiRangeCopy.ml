(* AsciiRangeCopy.ml - Copy runs of bytes converted individually to scalar Chars. *)
[@@@warning "-4"]

module C = CheckedAST
module N = NonEmptyList
module F = FunctionIdMap

let ( let* ) = Option.bind

(* Only a direct Some binding qualifies. The other branch remains in the
   original loop for failures, including user-defined error handling. *)
let someArm cases =
  let arm (case : C.matchCase) =
    match (case.C.guard, N.toList case.C.patterns) with
    | None, [ C.PConstructor (id, patterns) ] ->
        Some (AST.qualifiedConstructorName id, patterns, case.C.body)
    | _ -> None
  in
  match List.map arm (N.toList cases) with
  | [
      Some ("Darklang.Stdlib.Option.Option.Some", [ C.PVariable x ], body);
      Some ("Darklang.Stdlib.Option.Option.None", [], _);
    ]
  | [
      Some ("Darklang.Stdlib.Option.Option.None", [], _);
      Some ("Darklang.Stdlib.Option.Option.Some", [ C.PVariable x ], body);
    ] ->
      Some (x, body)
  | _ -> None

let isByteRead named definitions source index = function
  | C.Call (id, { N.head = text; tail = [ offset ] })
    when text = source && offset = index -> (
      let* (reader : C.functionDef) = F.tryFind id (Lazy.force definitions) in
      match (N.toList reader.C.params, reader.C.body) with
      | ( [ (s, _); (i, _) ],
          C.Match
            ( C.Call (get, { N.head = C.Local str; tail = [ C.Local at ] }),
              cases ) )
        when str = s && at = i && named get "Darklang.Stdlib.String.getByteAt"
        -> (
          let* byte, body = someArm cases in
          match body with
          | C.Call (convert, { N.head = C.Local b; tail = [] })
            when b = byte && named convert "Darklang.Stdlib.Int64.fromUInt8" ->
              Some ()
          | _ -> None)
      | _ -> None)
  | _ -> None

let recognize symbols definitions (f : C.functionDef) =
  let named id name = C.functionName id symbols = Some name in
  let unary name = function
    | C.Call (target, { N.head; tail = [] }) when named target name -> Some head
    | _ -> None
  in
  (* Only erase a binding along a chain of unary conversions. There is
     exactly one evaluation and no intervening computation. The unmodified
     loop still handles failed reads and conversions. *)
  let rec input id value = function
    | C.Local x when x = id -> Some value
    | C.Call (fn, { N.head; tail = [] }) ->
        let* arg = input id value head in
        Some (C.Call (fn, N.singleton arg))
    | _ -> None
  in
  let rec finishValue = function
    | C.Let (C.LPVariable id, value, body) ->
        let* body = finishValue body in
        input id value body
    | x -> Some x
  in
  let rec conversion = function
    | C.Match (convert, cases) -> Some (convert, cases)
    | C.Let (C.LPVariable id, value, body) ->
        let* convert, cases = conversion body in
        let* convert = input id value convert in
        Some (convert, cases)
    | _ -> None
  in
  match (N.toList f.C.params, f.C.body) with
  | ( [ (s, _); (i, _); (limit, _); (acc, _) ],
      C.If
        ( (C.BinOp (AST.Gte, index, stop) | C.BinOp (AST.Lte, stop, index)),
          finish,
          loop ) )
    when index = C.Local i && stop = C.Local limit -> (
      let* finish = finishValue finish in
      let* convert, cases = conversion loop in
      let* reversed = unary "Darklang.Stdlib.String.fromList" finish in
      let* chars = unary "Darklang.Stdlib.List.reverse_char" reversed in
      let* scalar = unary "Darklang.Stdlib.Char.fromCodepoint" convert in
      let* checked = unary "Builtin.unwrap" scalar in
      let* byte = unary "Darklang.Stdlib.UInt32.fromInt64" checked in
      let* () = isByteRead named definitions (C.Local s) index byte in
      let* ch, step = someArm cases in
      match step with
      | C.Call
          ( self,
            {
              N.head = C.Local text;
              tail =
                [
                  ( C.BinOp (AST.Add, C.Local current, C.Int64Literal 1L)
                  | C.BinOp (AST.Add, C.Int64Literal 1L, C.Local current) );
                  bound;
                  C.Call (push, { N.head = prior; tail = [ C.Local item ] });
                ];
            } )
        when self = f.C.id && text = s && current = i && bound = stop
             && chars = C.Local acc && prior = chars && item = ch
             && named push "Darklang.Stdlib.List.prepend_char" ->
          Some (C.Local s, index, stop, chars)
      | _ -> None)
  | _ -> None

let run program =
  let symbols, tops = C.viewProgram program in
  let kernel name =
    C.tryFindFunctionId ("Darklang.Stdlib.String." ^ name) symbols
  in
  match (kernel "__canCopyAsciiRange", kernel "__byteSlice") with
  | Some guard, Some copy ->
      let definitions =
        lazy
          (List.fold_left
             (fun defs -> function
               | C.FunctionDef f -> F.add f.C.id f defs | _ -> defs)
             F.empty tops)
      in
      let rewrite = function
        | C.FunctionDef
            ({ C.body = C.If (_, _, (C.Match _ | C.Let _)); _ } as f) as top
          -> (
            match recognize symbols definitions f with
            | Some (source, index, stop, chars) ->
                let test =
                  C.Call (guard, N.fromList [ source; index; stop; chars ])
                in
                let fast = C.Call (copy, N.fromList [ source; index; stop ]) in
                C.FunctionDef { f with C.body = C.If (test, fast, f.C.body) }
            | None -> top)
        | top -> top
      in
      C.programFromCheckedParts (symbols, List.map rewrite tops)
  | _ -> program
