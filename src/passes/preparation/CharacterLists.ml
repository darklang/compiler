(* CharacterLists.ml - Fuse checked character list conversions before closure lifting. *)
[@@@warning "-4"]

module C = CheckedAST
module N = NonEmptyList

(* Match resolved declarations, while a named callback still has its original
   identity. Each replacement evaluates the input once and in the same order. *)
let run ~mayCall program =
  let symbols, tops = C.viewProgram program in
  let resolve name = C.tryFindFunctionId name symbols in
  let fromList = resolve "Darklang.Stdlib.String.fromList" in
  let reverse = resolve "Darklang.Stdlib.List.reverse_char" in
  let map = resolve "Darklang.Stdlib.List.map_char_str" in
  let toString = resolve "Darklang.Stdlib.Char.__toString" in
  let fromChar = resolve "Darklang.Stdlib.String.fromChar" in
  let reversed = resolve "Darklang.Stdlib.String.__fromReversedChars" in
  let view = resolve "__char_list_to_strings" in
  let rewrite () expr =
    let unary target arg =
      match target with Some id -> C.Call (id, N.singleton arg) | None -> expr
    in
    let result =
      match expr with
      | C.Call (target, { N.head = C.ListLiteral [ c ]; tail = [] })
        when Some target = fromList ->
          unary fromChar c
      | C.Call
          ( target,
            { N.head = C.Call (rev, { N.head = chars; tail = [] }); tail = [] }
          )
        when Some target = fromList && Some rev = reverse ->
          unary reversed chars
      | C.Call (target, { N.head = chars; tail = [ C.FuncRef callback ] })
        when Some target = map
             && (Some callback = toString || Some callback = fromChar) ->
          unary view chars
      | _ -> expr
    in
    (result, ())
  in
  let body expr = fst (CheckedExpressionMap.mapExpr rewrite () expr) in
  let candidate id = Some id = fromList || Some id = map in
  let visit = function
    | C.FunctionDef f when mayCall f.C.id candidate ->
        C.FunctionDef { f with C.body = body f.C.body }
    | C.Expression expr -> C.Expression (body expr)
    | C.ValueDef v -> C.ValueDef { v with C.body = body v.C.body }
    | (C.TypeDef _ | C.FunctionDef _) as top -> top
  in
  C.programFromCheckedParts (symbols, List.map visit tops)
