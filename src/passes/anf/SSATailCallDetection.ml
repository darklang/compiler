(* SSATailCallDetection.ml - Preserve ownership-safe tail calls on SSA ANF blocks. *)
[@@@warning "-4"]

open ANF
module A = ANF
module S = SSAANF
module M = RcTypeFacts.TempMap
module Set = RcValueFacts.TempSet

let isRefCountDec = function
  | RefCountDec _ | RefCountDecString _ | RefCountDecBlob _ | RefCountDecInt _
    ->
      true
  | _ -> false

let convertToTailCall = function
  | Call (name, args) | BorrowedCall (name, args) -> TailCall (name, args)
  | IndirectCall (func, args) -> IndirectTailCall (func, args)
  | ClosureCall (closure, args) -> ClosureTailCall (closure, args)
  | cexpr -> cexpr

let isCallExpr = function
  | Call _ | BorrowedCall _ | IndirectCall _ | ClosureCall _ -> true
  | _ -> false

(*
   extendAliasRoots canonicalizes the source before insertion, so every map
   value is already a root rather than another link in an alias chain.
*)
let canonicalTempId aliasRoots tempId =
  Option.value ~default:tempId (M.find_opt tempId aliasRoots)

let extendAliasRoots aliasRoots tempId = function
  | Atom (Var tid) | TypedAtom (Var tid, _) ->
      M.add tempId (canonicalTempId aliasRoots tid) aliasRoots
  | _ -> aliasRoots

(*
   The temps a projection's result borrows from: a field or element read, a
   backing pointer, or a call that returns a value aliased into its arguments.
   Such a result is only valid while its sources are, so a release of a source
   cannot move ahead of a tail call that passes the result.
*)
let borrowSources cexpr =
  let ofAtom = function Var tid -> [ tid ] | _ -> [] in
  match cexpr with
  | TupleGet (source, _)
  | RecordGet (_, source, _)
  | RawGet (source, _, _)
  | StringToRawPtr source
  | BlobToRawPtr source
  | DictToRawPtr source
  | ListToRawPtr source ->
      ofAtom source
  | BorrowedCall (_, args) -> List.concat_map ofAtom args
  | _ -> []

let extendBorrowRoots aliasRoots borrowRoots tempId cexpr =
  let roots =
    List.fold_left
      (fun acc source ->
        let root = canonicalTempId aliasRoots source in
        let inherited =
          Option.value ~default:Set.empty (M.find_opt root borrowRoots)
        in
        Set.union inherited (Set.add root acc))
      Set.empty (borrowSources cexpr)
  in
  let inheritedByAlias =
    match cexpr with
    | Atom (Var tid) | TypedAtom (Var tid, _) ->
        Option.value ~default:Set.empty
          (M.find_opt (canonicalTempId aliasRoots tid) borrowRoots)
    | _ -> Set.empty
  in
  let all = Set.union roots inheritedByAlias in
  if Set.is_empty all then borrowRoots else M.add tempId all borrowRoots

let tailCallArgTempIds aliasRoots borrowRoots retainedBorrowRoots cexpr =
  let addAtom temps = function
    | Var tid ->
        let root = canonicalTempId aliasRoots tid in
        let borrowed =
          if Set.mem root retainedBorrowRoots then Set.empty
          else
            Option.value ~default:Set.empty
              (match M.find_opt tid borrowRoots with
              | Some _ as value -> value
              | None -> M.find_opt root borrowRoots)
        in
        Set.union borrowed (Set.add root temps)
    | _ -> temps
  in
  match cexpr with
  | TailCall (_, args) -> List.fold_left addAtom Set.empty args
  | IndirectTailCall (func, args) | ClosureTailCall (func, args) ->
      List.fold_left addAtom (addAtom Set.empty func) args
  | _ -> Set.empty

let atomOverlapsTailArgs aliasRoots tailArgTemps = function
  | Var tid -> Set.mem (canonicalTempId aliasRoots tid) tailArgTemps
  | _ -> false

let rec collectMovableDecPrefix aliasRoots tailArgTemps = function
  | ((_, RefCountDec (Var released, _, _, _)) as binding) :: rest ->
      let movable, remaining =
        collectMovableDecPrefix aliasRoots tailArgTemps rest
      in
      if Set.mem (canonicalTempId aliasRoots released) tailArgTemps then
        (movable, binding :: remaining)
      else (binding :: movable, remaining)
  | ((_, (RefCountDecString atom | RefCountDecBlob atom | RefCountDecInt atom))
     as binding)
    :: rest ->
      let movable, remaining =
        collectMovableDecPrefix aliasRoots tailArgTemps rest
      in
      if atomOverlapsTailArgs aliasRoots tailArgTemps atom then
        (movable, binding :: remaining)
      else (binding :: movable, remaining)
  | remaining -> ([], remaining)

let rec leadingRetainedParams paramIds = function
  | ( _,
      ( RefCountInc (Var tid, _, _, _)
      | RefCountIncString (Var tid)
      | RefCountIncBlob (Var tid) ) )
    :: rest
    when Set.mem tid paramIds ->
      Set.add tid (leadingRetainedParams paramIds rest)
  | _ -> Set.empty

(*
   Transfer the owned replacement record into the next loop iteration. RC
   insertion marks this shape by retaining the initial parameter and releasing
   the previous parameter before the call. The post-call release belongs to the
   ordinary recursive frame; a loop instead adopts that argument's ownership.
   A call whose only cleanup releases an owned list or sum it hands on unchanged
   is the same shape: the next iteration keeps that parameter's ownership.
*)
let canTransferOwnedSelfTailArguments aliasRoots borrowRoots ownedParams
    releasedTemps (func : S.functionDef) tailCall operations =
  let typedParams = func.S.typedParams in
  let cleanups =
    if
      List.for_all
        (function
          | _, (RefCountDec _ | RefCountDecString _) -> true | _ -> false)
        operations
    then Some operations
    else None
  in
  let handsOnItself = function
    | Some
        [
          ( _,
            ( RefCountDec (Var released, _, _, _)
            | RefCountDecString (Var released) ) );
        ] -> (
        match tailCall with
        | TailCall (target, args) ->
            (* A scanner may carry the same sum (including an owned payload)
               through a transition. Only an entry retain survives the jump.
               A second argument must neither alias nor borrow that state. *)
            let unchangedSum () =
              target = func.S.id
              && List.mem released func.S.entryRetained
              && (not (Set.mem released releasedTemps))
              &&
              let others =
                List.filter_map Fun.id
                  (List.map2
                     (fun (param : typedParam) arg ->
                       if param.id = released then None else Some arg)
                     typedParams args)
              in
              not
                (Set.mem released
                   (tailCallArgTempIds aliasRoots borrowRoots Set.empty
                      (TailCall (target, others))))
            in
            List.exists2
              (fun (param : typedParam) arg ->
                arg = Var released && param.id = released
                && Set.mem param.id ownedParams
                &&
                match param.typ with
                | AST.TList _ -> true
                | AST.TSum _ ->
                    (* Match loopStateParams. A constructor accumulator hands
                       its root back to the caller and must keep its cleanup. *)
                    param.typ <> func.S.returnType && unchangedSum ()
                | _ -> false)
              typedParams args
        | _ -> false)
    | _ -> false
  in
  if
    (List.length typedParams
    = match tailCall with TailCall (_, args) -> List.length args | _ -> -1)
    && handsOnItself cleanups
  then true
  else
    match (tailCall, cleanups) with
    | TailCall (_, args), Some cleanups -> (
        let cleanupRoots =
          List.map
            (fun (_, cleanup) ->
              match cleanup with
              | RefCountDec (Var tid, _, _, _) | RefCountDecString (Var tid) ->
                  canonicalTempId aliasRoots tid
              | _ ->
                  Crash.crash "SSA tail-call detection: unexpected cleanup kind")
            cleanups
        in
        let cleanupRootSet = Set.of_list cleanupRoots in
        let rec matchingOwnedParams paramsRemaining argsRemaining =
          match (paramsRemaining, argsRemaining) with
          | [], [] -> Some []
          | (param : typedParam) :: paramsRest, arg :: argsRest ->
              Option.map
                (fun matches ->
                  match arg with
                  | Var argTemp
                    when Set.mem
                           (canonicalTempId aliasRoots argTemp)
                           cleanupRootSet
                         && Set.mem param.id ownedParams
                         && Set.mem
                              (canonicalTempId aliasRoots param.id)
                              releasedTemps ->
                      (param.id, canonicalTempId aliasRoots argTemp) :: matches
                  | _ -> matches)
                (matchingOwnedParams paramsRest argsRest)
          | _ -> None
        in
        match matchingOwnedParams typedParams args with
        | Some matches ->
            let matchedRoots = List.map snd matches in
            let everyCleanupTransferredExactlyOnce =
              cleanupRoots <> []
              && List.length cleanupRoots = Set.cardinal cleanupRootSet
              && List.length matchedRoots = List.length cleanupRoots
              && Set.equal (Set.of_list matchedRoots) cleanupRootSet
            in
            (* The next iteration releases its loop state once that state is
             dead, which may come before another argument's last use, so no
             other argument may point into a transferred value. *)
            let borrowsTransferred = function
              | Var tid ->
                  let root = canonicalTempId aliasRoots tid in
                  (not (Set.mem root cleanupRootSet))
                  && not
                       (Set.disjoint cleanupRootSet
                          (Option.value ~default:Set.empty
                             (match M.find_opt tid borrowRoots with
                             | Some _ as sources -> sources
                             | None -> M.find_opt root borrowRoots)))
              | _ -> false
            in
            everyCleanupTransferredExactlyOnce
            && not (List.exists borrowsTransferred args)
        | None -> false)
    | _ -> false

let isEligibleFunctionName name =
  let starts prefix = String.starts_with ~prefix name in
  let isJsonOwnershipBoundary =
    starts "Darklang.Stdlib.Json.__view"
    || List.mem name
         [
           "Darklang.Stdlib.Json.__stripLeadingZeroes";
           "Darklang.Stdlib.Json.__shiftIntegerDigits";
           "Darklang.Stdlib.Json.__applyIntegerExponent";
           "Darklang.Stdlib.Json.__unsignedIntegerLexeme";
           "Darklang.Stdlib.Json.__normalizeIntegerMagnitude";
           "Darklang.Stdlib.Json.__integerLexeme";
         ]
  in
  let isGeneratedJsonRootDecoder =
    starts "__dark_json_decode_"
    && (not (starts "__dark_json_decode_list_"))
    && not (starts "__dark_json_decode_dict_")
  in
  name <> "_start"
  && (not isJsonOwnershipBoundary)
  && not isGeneratedJsonRootDecoder

type facts = {
  aliases : A.tempId M.t;
  borrows : Set.t M.t;
  retained : Set.t;
  released : Set.t;
}

let emptyFacts =
  {
    aliases = M.empty;
    borrows = M.empty;
    retained = Set.empty;
    released = Set.empty;
  }

let advance facts (id, operation) =
  let root = canonicalTempId facts.aliases in
  let retained, released =
    match operation with
    | A.RefCountInc (A.Var value, _, _, _)
    | A.RefCountIncString (A.Var value)
    | A.RefCountIncBlob (A.Var value)
    | A.RefCountIncInt (A.Var value) ->
        (Set.add (root value) facts.retained, facts.released)
    | A.RefCountDec (A.Var value, _, _, _)
    | A.RefCountDecString (A.Var value)
    | A.RefCountDecBlob (A.Var value)
    | A.RefCountDecInt (A.Var value) ->
        ( Set.remove (root value) facts.retained,
          Set.add (root value) facts.released )
    | _ -> (facts.retained, facts.released)
  in
  {
    aliases = extendAliasRoots facts.aliases id operation;
    borrows = extendBorrowRoots facts.aliases facts.borrows id operation;
    retained;
    released;
  }

(*
   An alias or ownership event is certain only if every incoming path has
   it. A borrow may depend on any predecessor, so retain every source.
*)
let mergeFacts left right =
  {
    aliases =
      M.filter
        (fun id root -> M.find_opt id right.aliases = Some root)
        left.aliases;
    borrows =
      M.fold
        (fun id sources acc ->
          M.add id
            (Set.union
               (Option.value ~default:Set.empty (M.find_opt id acc))
               sources)
            acc)
        right.borrows left.borrows;
    retained = Set.inter left.retained right.retained;
    released = Set.inter left.released right.released;
  }

let addEdgeParameters (target : S.block) args facts =
  if List.length target.S.parameters <> List.length args then
    Crash.crash
      "SSA tail-call detection: edge argument count does not match block \
       parameters";
  List.fold_left2
    (fun current (param : A.typedParam) arg ->
      match arg with
      | A.Var source ->
          let root = canonicalTempId current.aliases source in
          let inherited =
            Option.value ~default:Set.empty
              (match M.find_opt source current.borrows with
              | Some _ as sources -> sources
              | None -> M.find_opt root current.borrows)
          in
          {
            current with
            aliases = M.add param.A.id root current.aliases;
            borrows =
              (if Set.is_empty inherited then current.borrows
               else M.add param.A.id inherited current.borrows);
          }
      | _ -> current)
    facts target.S.parameters args

(*
   Propagate ownership-sensitive facts through SSA edges to a fixed point.
   Loop headers can receive another predecessor after their first visit.
*)
let equalFacts left right =
  M.equal ( = ) left.aliases right.aliases
  && M.equal Set.equal left.borrows right.borrows
  && Set.equal left.retained right.retained
  && Set.equal left.released right.released

(* blocks are settled in reverse postorder: taken last-in-first-out, a block
   below a run of joins was revisited once per path into it *)
let reversePostorder (func : S.functionDef) =
  let successors label =
    match S.LabelMap.find_opt label func.S.blocks with
    | Some { S.terminator = S.Jump (target, _); _ } -> [ target ]
    | Some { S.terminator = S.Branch (_, yes, no); _ } -> [ yes; no ]
    | _ -> []
  in
  let rec visit (seen, order) label =
    if S.LabelMap.mem label seen then (seen, order)
    else
      let seen, order =
        List.fold_left visit
          (S.LabelMap.add label () seen, order)
          (successors label)
      in
      (seen, label :: order)
  in
  snd (visit (S.LabelMap.empty, []) func.S.entry)

module Pending = Stdlib.Set.Make (Int)

let incomingFacts (func : S.functionDef) =
  let order = Array.of_list (reversePostorder func) in
  let rank =
    snd
      (Array.fold_left
         (fun (index, ranks) label ->
           (index + 1, S.LabelMap.add label index ranks))
         (0, S.LabelMap.empty) order)
  in
  let rec settle known pending =
    match Pending.min_elt_opt pending with
    | None -> known
    | Some index -> (
        let rest = Pending.remove index pending in
        let label = order.(index) in
        match
          ( S.LabelMap.find_opt label known,
            S.LabelMap.find_opt label func.S.blocks )
        with
        | Some facts, Some block ->
            let after = List.fold_left advance facts block.S.operations in
            let edges =
              match block.S.terminator with
              | S.Return _ -> []
              | S.Jump (target, args) -> [ (target, args) ]
              | S.Branch (_, yes, no) -> [ (yes, []); (no, []) ]
            in
            let known, pending =
              List.fold_left
                (fun (current, queue) (label, args) ->
                  match
                    ( S.LabelMap.find_opt label func.S.blocks,
                      S.LabelMap.find_opt label rank )
                  with
                  | Some target, Some index ->
                      let candidate = addEdgeParameters target args after in
                      let next =
                        match S.LabelMap.find_opt label current with
                        | None -> candidate
                        | Some previous -> mergeFacts previous candidate
                      in
                      if
                        match S.LabelMap.find_opt label current with
                        | Some previous -> equalFacts previous next
                        | None -> false
                      then (current, queue)
                      else
                        ( S.LabelMap.add label next current,
                          Pending.add index queue )
                  | _ -> (current, queue))
                (known, rest) edges
            in
            settle known pending
        | _ -> settle known rest)
  in
  settle (S.LabelMap.singleton func.S.entry emptyFacts) (Pending.singleton 0)

let rewriteReturningBlock isCurrentMember func owned returned facts operations =
  let rec rewrite facts = function
    | [] -> []
    | ((id, operation) as binding) :: rest ->
        if
          isCallExpr operation && returned = A.Var id
          && List.for_all (fun (_, operation) -> isRefCountDec operation) rest
        then
          let tailCall = convertToTailCall operation in
          let arguments =
            tailCallArgTempIds facts.aliases facts.borrows facts.retained
              tailCall
          in
          let movable, remaining =
            collectMovableDecPrefix facts.aliases arguments rest
          in
          let transfers =
            match tailCall with
            | TailCall (target, _) when isCurrentMember target ->
                canTransferOwnedSelfTailArguments facts.aliases facts.borrows
                  owned facts.released func tailCall remaining
            | _ -> false
          in
          if remaining = [] || transfers then movable @ [ (id, tailCall) ]
          else binding :: rewrite (advance facts binding) rest
        else binding :: rewrite (advance facts binding) rest
  in
  rewrite facts operations

let detect recursiveMembers (func : S.functionDef) =
  if not (isEligibleFunctionName func.S.name) then func
  else
    let facts = incomingFacts func in
    let params =
      Set.of_list
        (List.map (fun (param : A.typedParam) -> param.A.id) func.S.typedParams)
    in
    let entry =
      match S.LabelMap.find_opt func.S.entry func.S.blocks with
      | Some block -> block
      | None -> Crash.crash "SSA tail-call detection: missing entry block"
    in
    let owned = leadingRetainedParams params entry.S.operations in
    let isCurrentMember target =
      match
        ( FunctionIdMap.tryFind func.S.id recursiveMembers,
          FunctionIdMap.tryFind target recursiveMembers )
      with
      | Some current, Some other ->
          current.AST.typed.AST.resolved.AST.parsed.AST.binding
          = other.AST.typed.AST.resolved.AST.parsed.AST.binding
      | None, None -> target = func.S.id
      | _ -> false
    in
    let transform label (block : S.block) =
      match (block.S.terminator, S.LabelMap.find_opt label facts) with
      | S.Return value, Some facts ->
          let operations =
            rewriteReturningBlock isCurrentMember func owned value facts
              block.S.operations
          in
          { block with S.operations }
      | _ -> block
    in
    { func with S.blocks = S.LabelMap.mapi transform func.S.blocks }
