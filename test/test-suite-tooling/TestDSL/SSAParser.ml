(* SSAParser.ml - Parse compact, single-block SSA fixtures. *)
open Dark_compiler
open ANF
open DSLPattern
module S = SSAANF
module F = RcTypeFacts

let ( let* ) = Result.bind

(*
   Parse temp ID from text like "t0", "t1", etc.
*)
let parseTempId text =
  let trimmed = Text.trim text in
  let invalid () =
    Error ("Invalid temp id '" ^ trimmed ^ "' (expected 't0', 't1', etc.)")
  in
  match matched [ literal "t"; Capture [ digits ] ] trimmed with
  | Some groups -> (
      match Text.tryParseInt32 groups.(1) with
      | Some id -> Ok (TempId (Int32.to_int id))
      | None -> invalid ())
  | None -> invalid ()

(*
   Parse atom (literal or temp variable)
*)
let parseAtom text =
  let text = Text.trim text in
  match matched [ literal "u64["; Capture [ digits ]; literal "]" ] text with
  | Some groups -> (
      match integer 64 false groups.(1) with
      | Some value ->
          Ok
            (IntLiteral
               (UInt64
                  (Z.to_int64
                     (if Z.testbit value 63 then
                        Z.sub value (Z.shift_left Z.one 64)
                      else value))))
      | None -> Error ("Invalid UInt64 literal '" ^ text ^ "'"))
  | None -> (
      match
        matched
          [ literal "str["; Capture [ Repeat (Dot, 0, true) ]; literal "]" ]
          text
      with
      | Some groups ->
          Result.map
            (fun text -> StringLiteral text)
            (Common.parseEscapedText groups.(1))
      | None -> (
          match parseTempId text with
          | Ok tid -> Ok (Var tid)
          | Error _ -> (
              match int64 text with
              | Some n -> Ok (IntLiteral (Int64 n))
              | None ->
                  Error
                    ("Invalid atom '" ^ text
                   ^ "' (expected a literal or temp variable)"))))

(*
   Parse binary operator
*)
let parseOp text =
  match Text.trim text with
  | "+" -> Ok Add
  | "-" -> Ok Sub
  | "*" -> Ok Mul
  | "/" -> Ok Div
  | op -> Error ("Invalid operator '" ^ op ^ "' (expected +, -, *, or /)")

(*
   Parse complex expression (right side of let binding)
   Try binary operation: "2 + 3" or "t0 * t1"
   Just an atom
*)
let parseCExpr text =
  let text = Text.trim text in
  match
    matched
      [
        Capture [ Repeat (Dot, 1, false) ];
        space;
        Capture
          [
            Alternatives
              (List.map (fun op -> [ literal op ]) [ "+"; "-"; "*"; "/" ]);
          ];
        space;
        Capture [ any ];
      ]
      text
  with
  | Some groups ->
      let* left = parseAtom groups.(1) in
      let* op = parseOp groups.(2) in
      let* right = parseAtom groups.(3) in
      Ok (Prim (op, left, right))
  | None -> Result.map (fun atom -> Atom atom) (parseAtom text)

(*
   Parse a single SSA block
   Try return pattern: "return t0"
   Try let pattern: "let t0 = 3 + 4"
*)
let rec parseBlock lineNum operationsRev = function
  | [] -> Error "Unexpected end of input (expected 'return')"
  | line :: rest -> (
      let line = Text.trim line in
      match matched [ literal "return"; spaces; Capture [ any ] ] line with
      | Some groups -> (
          match rest with
          | _ :: _ ->
              Error
                (Printf.sprintf "Line %d: Unexpected line after return"
                   (lineNum + 1))
          | [] ->
              Result.map_error
                (fun e -> Printf.sprintf "Line %d: %s" lineNum e)
                (Result.map
                   (fun atom -> (List.rev operationsRev, atom))
                   (parseAtom groups.(1))))
      | None -> (
          match
            matched
              [
                literal "let";
                spaces;
                Capture [ literal "t"; digits ];
                space;
                literal "=";
                space;
                Capture [ any ];
              ]
              line
          with
          | Some groups ->
              let prefix e = Printf.sprintf "Line %d: %s" lineNum e in
              let* tid = Result.map_error prefix (parseTempId groups.(1)) in
              let* cexpr = Result.map_error prefix (parseCExpr groups.(2)) in
              parseBlock (lineNum + 1) ((tid, cexpr) :: operationsRev) rest
          | None ->
              Error
                (Printf.sprintf "Line %d: Expected 'let' or 'return', got: %s"
                   lineNum line)))

let parseSSA text =
  let* operations, returned =
    parseBlock 1 [] (Common.stripCommentsAndEmpty text)
  in
  let context =
    F.create StringOrder.Map.empty StringOrder.Map.empty StringOrder.Map.empty
      FunctionIdMap.empty StringOrder.Map.empty
      StringOrder.Map.empty StringOrder.Map.empty
  in
  let* context =
    List.fold_left
      (fun result ((TempId id as binding), operation) ->
        let* context = result in
        if F.TempMap.mem binding context.F.tempTypes then
          Error (Printf.sprintf "Duplicate SSA definition t%d" id)
        else
          match F.inferCExprType context operation with
          | Some typ ->
              Ok
                (F.withTempTypes context
                   (F.TempMap.add binding typ context.F.tempTypes))
          | None ->
              Error (Printf.sprintf "Missing type for SSA definition t%d" id))
      (Ok context) operations
  in
  match F.inferAtomType context returned with
  | None -> Error "Missing type for SSA return value"
  | Some returnType ->
      let entry = S.Label 0 in
      let block : S.block =
        {
          S.label = entry;
          parameters = [];
          operations;
          terminator = S.Return returned;
        }
      in
      Ok
        {
          S.id = AST.functionId 0L;
          name = "_start";
          typedParams = [];
          returnType;
          returnOwnership = OwnedReturn;
          entry;
          blocks = S.LabelMap.singleton entry block;
          freshValueTypes = context.F.tempTypes;
          entryRetained = [];
        }
