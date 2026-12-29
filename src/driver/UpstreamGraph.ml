(* UpstreamGraph.ml - Bind upstream source references at pinning. Availability
   depends on the compiler and supplements in the current library build. *)
[@@@warning "-4"]

module S = SourceSelection
module W = WrittenTypes
open! W
open! S
module M = StringOrder.Map
module Names = StringOrder.Set
module R = NameResolution

let ( let* ) = Result.bind

(* Keep unresolved external references. A compiler upgrade can supply them
   without changing the imported source or the graph. *)
type edge = Declaration of string | Builtin of string | ExternalType of string
type t = edge list M.t

let key (n : S.node) = n.file ^ "\t" ^ n.name

let parameters ps =
  List.filter_map
    (function
      | W.FPUnit _ -> None | W.FPNormal (_, _, typ, _, _, _, _) -> Some typ)
    ps

let signature (f : W.fnDecl) = f.returnType :: parameters f.parameters

let fnNames (f : W.fnDecl) =
  let bound =
    List.filter_map
      (function
        | W.FPUnit _ -> None
        | W.FPNormal (_, id, _, _, _, _, _) -> Some id.W.name)
      f.parameters
  in
  WrittenLetSupport.freeNames f.body
  |> List.filter (fun name -> not (List.mem name bound))

let typeReferences = function
  | W.DFunction f -> signature f
  | W.DValue v -> Option.to_list v.typ
  | W.DType t -> (
      match t.definition with
      | W.TDAlias target -> [ target ]
      | W.TDRecord fields ->
          List.map (fun ((field : W.recordFieldSyntax), _) -> field.typ) fields
      | W.TDEnum cases ->
          List.concat_map
            (fun (_, case) ->
              List.map
                (fun (field : W.enumFieldSyntax) -> field.typ)
                case.W.fields)
            cases)
  | W.DTrait t ->
      List.concat_map
        (fun (m : W.traitMethodDecl) -> m.returnType :: parameters m.parameters)
        t.methods
  | W.DImpl i ->
      (i.forType :: i.trait_.typeArgs)
      @ List.concat_map
          (function
            | W.IMethod f -> signature f | W.IAlias v -> Option.to_list v.typ)
          i.members
  | _ -> []

let reads = function
  | W.DFunction f -> fnNames f
  | W.DValue v -> WrittenLetSupport.freeNames v.body
  | W.DImpl i ->
      List.concat_map
        (function
          | W.IMethod f -> fnNames f
          | W.IAlias v -> WrittenLetSupport.freeNames v.body)
        i.members
  | _ -> []

let build sources =
  let nodes =
    List.concat_map (fun (file, source) -> S.nodes file source) sources
    |> List.filter (fun (n : S.node) ->
        match n.declaration with
        | W.DTest _ | W.DAssertion _ | W.DExpr _ | W.DModule _ -> false
        | _ -> true)
  in
  let types, callables =
    List.fold_left
      (fun (types, callables) (n : S.node) ->
        match n.declaration with
        | W.DType _ -> (Names.add n.name types, callables)
        | W.DValue _ | W.DFunction _ -> (types, Names.add n.name callables)
        | _ -> (types, callables))
      (Names.empty, Names.empty) nodes
  in
  let row (n : S.node) =
    let resolve context inventory name =
      R.candidateSpellings context n.path name
      |> List.find_opt (fun k -> Names.mem k inventory)
    in
    let value name =
      match resolve R.Callable callables name with
      | Some k -> Some (Declaration k)
      | None when String.starts_with ~prefix:"Builtin." name ->
          Some (Builtin name)
      | None -> None
    in
    let typ name =
      match resolve R.Type types name with
      | Some k -> Declaration k
      | None -> ExternalType name
    in
    let references =
      List.concat_map WrittenSource.typeNames (typeReferences n.declaration)
    in
    ( key n,
      List.sort_uniq compare
        (List.map typ references @ List.filter_map value (reads n.declaration))
    )
  in
  List.map row nodes |> M.of_list

let encode ~revision graph =
  let edge = function
    | Declaration name -> name
    | Builtin name -> "!" ^ name
    | ExternalType name -> "?" ^ name
  in
  let rows =
    M.bindings graph
    |> List.map (fun (k, edges) ->
        String.concat "\t" (k :: List.map edge edges))
  in
  String.concat "\n"
    (("# Upstream references v1 " ^ revision ^ " (!builtin, ?external type)")
    :: rows)
  ^ "\n"

let decode input =
  let edge name =
    let rest () = String.sub name 1 (String.length name - 1) in
    match name.[0] with
    | '!' -> Builtin (rest ())
    | '?' -> ExternalType (rest ())
    | _ -> Declaration name
  in
  let add graph line =
    let* graph = graph in
    match String.split_on_char '\t' line with
    | [ "" ] -> Ok graph
    | file :: name :: edges
      when file <> "" && name <> ""
           && List.for_all
                (fun s ->
                  s <> ""
                  && ((not (String.starts_with ~prefix:"!" s))
                     || String.starts_with ~prefix:"!Builtin." s
                        && String.length s > 9)
                  && s <> "?")
                edges ->
        let k = file ^ "\t" ^ name in
        if M.mem k graph then Error ("Duplicate upstream graph entry: " ^ k)
        else Ok (M.add k (List.map edge edges) graph)
    | _ -> Error ("Invalid upstream graph row: " ^ line)
  in
  match String.split_on_char '\n' input with
  | header :: rows
    when String.starts_with ~prefix:"# Upstream references v1 " header ->
      List.fold_left add (Ok M.empty) rows
  | _ -> Error "Invalid upstream graph header"

(* A reverse edge is needed only for a body actually provided by upstream.
   A replacement supplies the public name even if the original body fails. *)
type dependencies = string list M.t

let addCaller name caller callers =
  M.update name
    (fun previous -> Some (caller :: Option.value previous ~default:[]))
    callers

(* Checked calls also cover aliases, implicit dispatch and compiler-provided
   bodies which were absent when the upstream sources were pinned. *)
let withChecked callers graph =
  M.fold
    (fun caller names callers ->
      Names.fold
        (fun name callers -> addCaller name caller callers)
        names callers)
    graph callers

let close callers failures =
  let rec propagate failed = function
    | [] -> failed
    | name :: pending ->
        let add (failed, pending) caller =
          if M.mem caller failed then (failed, pending)
          else (M.add caller ("Requires " ^ name) failed, caller :: pending)
        in
        let failed, pending =
          List.fold_left add (failed, pending)
            (Option.value (M.find_opt name callers) ~default:[])
        in
        propagate failed pending
  in
  propagate failures (List.map fst (M.bindings failures))

let prepare graph ~imports ~providers =
  let intrinsic = DarkStdlib.buildModuleRegistry () in
  let provided =
    Names.of_list (List.map (fun (n : S.node) -> n.name) providers)
  in
  let builtin name =
    let short = String.sub name 8 (String.length name - 8) in
    M.mem name intrinsic || Names.mem name provided
    || List.mem name WrittenDeclarations.builtinFunctions
    || List.mem short WrittenApplicationSupport.names
    || Option.is_some (WrittenOperatorSupport.builtinInfix short)
    || Option.is_some (WrittenExpressions.builtinLiteral name)
  in
  let types =
    List.fold_left
      (fun types (n : S.node) ->
        match n.declaration with
        | W.DType _ -> Names.add n.name types
        | _ -> types)
      Names.empty providers
  in
  (* Only probe the external name itself. Nested arguments have their own
     edges, and their availability must not obscure the cause of failure. *)
  let externalType (n : S.node) name =
    List.exists
      (fun k -> Names.mem k types)
      (R.candidateSpellings R.Type n.path name)
    || typeReferences n.declaration
       |> List.concat_map WrittenSource.customTypes
       |> List.filter (fun t -> WrittenSource.qualifiedType t = name)
       |> List.for_all (fun (t : W.qualifiedTypeIdentifier) ->
           let typeArgs = List.map (fun _ -> W.TUnit W.synthRange) t.typeArgs in
           Result.is_ok
             (WrittenTypeSupport.resolveWrittenType
                WrittenTypeSupport.compilerAccess M.empty n.path Names.empty
                (W.TCustom { t with typeArgs })))
  in
  let add result (n : S.node) =
    let* state = result in
    let edge (callers, failed) = function
      | Declaration name -> (addCaller name n.name callers, failed)
      | Builtin name when not (builtin name) ->
          ( callers,
            M.add n.name ("Unknown function or value '" ^ name ^ "'") failed )
      | ExternalType name when not (externalType n name) ->
          (callers, M.add n.name ("Unknown type '" ^ name ^ "'") failed)
      | ExternalType _ | Builtin _ -> (callers, failed)
    in
    match M.find_opt (key n) graph with
    | Some edges -> Ok (List.fold_left edge state edges)
    | None -> Error ("Missing upstream graph entry: " ^ key n)
  in
  let* callers, failed = List.fold_left add (Ok (M.empty, M.empty)) imports in
  Ok (callers, close callers failed)
