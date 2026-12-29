(* declaration_report.ml - Report the recorded choices for whole declarations.
   The source inventory also contains individual trait members and tests. *)
open Dark_compiler
module S = SourceSelection
module W = WrittenTypes
module A = CompilerAnnotations

type row = string * string * A.disposition

let isDeclaration (node : S.node) =
  match node.S.declaration with
  | W.DFunction _ | W.DValue _ | W.DType _ | W.DTrait _ | W.DImpl _ -> true
  | W.DModule _ | W.DTest _ | W.DAssertion _ | W.DExpr _ -> false

(* Keep diagnostics on one TSV line, including multiline inferred types. *)
let singleLine = function
  | A.Blocked ({ diagnostic = Some text; _ } as reason) ->
      let diagnostic =
        String.map (function '\t' | '\r' | '\n' -> ' ' | c -> c) text
      in
      A.Blocked { reason with diagnostic = Some diagnostic }
  | ( A.Run | A.Replace _ | A.Excluded _ | A.ErrorMessage _ | A.Xfail _
    | A.Blocked { diagnostic = None; _ } ) as disposition ->
      disposition

let rows file source =
  if not (String.starts_with ~prefix:"upstream/packages/" file) then []
  else
    let path = String.sub file 9 (String.length file - 9) in
    S.nodes file source |> List.filter isDeclaration
    |> List.map (fun (n : S.node) ->
        (path, n.S.name, singleLine n.S.disposition))

let write path rows =
  let status = function
    | A.Run -> ("compiles", "")
    | A.Replace _ -> ("replaced", "")
    | A.Blocked { reason; diagnostic } ->
        (reason, Option.value diagnostic ~default:"")
    | A.Xfail _ | A.ErrorMessage _ | A.Excluded _ ->
        Crash.crash "Unexpected disposition for an imported declaration"
  in
  Out_channel.with_open_bin path (fun channel ->
      List.iter
        (fun (file, item, disposition) ->
          let name, diagnostic = status disposition in
          Printf.fprintf channel "%s\t%s\t%s\t%s\n" file item name diagnostic)
        (List.sort compare rows))
