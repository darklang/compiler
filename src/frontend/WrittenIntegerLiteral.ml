(* Representation and range checks for integer literals whose type comes from context. *)
[@@@warning "-4"]

module C = CheckedAST

let limits = function
  | AST.TInt8 -> Some (8, true)
  | AST.TInt16 -> Some (16, true)
  | AST.TInt32 -> Some (32, true)
  | AST.TInt64 -> Some (64, true)
  | AST.TInt128 -> Some (128, true)
  | AST.TUInt8 -> Some (8, false)
  | AST.TUInt16 -> Some (16, false)
  | AST.TUInt32 -> Some (32, false)
  | AST.TUInt64 -> Some (64, false)
  | AST.TUInt128 -> Some (128, false)
  | _ -> None

let isInteger typ = typ = AST.TInt || Option.is_some (limits typ)

let isSigned typ =
  typ = AST.TInt || Option.fold ~none:false ~some:snd (limits typ)

let validate typ value =
  match limits typ with
  | None when typ = AST.TInt -> Ok ()
  | None ->
      Error ("Expected " ^ StructuralFormat.semanticType typ ^ ", got TInt64")
  | Some (bits, signed) ->
      let valueAsBigInt = Z.of_int64 value in
      let bound = Z.shift_left Z.one (if signed then bits - 1 else bits) in
      let minimum = if signed then Z.neg bound else Z.zero in
      if Z.geq valueAsBigInt minimum && Z.lt valueAsBigInt bound then Ok ()
      else
        Error
          (Int64.to_string value ^ " does not fit in "
          ^ StructuralFormat.semanticType typ)

let contextualType expected value =
  let typ =
    match expected with
    | Some typ when isInteger typ -> typ
    | _ -> AST.TInt64
  in
  Result.map (fun () -> typ) (validate typ value)

let expression typ value =
  match typ with
  | AST.TInt8 -> C.Int8Literal (Int64.to_int value)
  | AST.TUInt8 -> C.UInt8Literal (Int64.to_int value)
  | AST.TInt16 -> C.Int16Literal (Int64.to_int value)
  | AST.TUInt16 -> C.UInt16Literal (Int64.to_int value)
  | AST.TInt32 -> C.Int32Literal (Int64.to_int32 value)
  | AST.TUInt32 -> C.UInt32Literal value
  | AST.TInt64 -> C.Int64Literal value
  | AST.TUInt64 -> C.UInt64Literal value
  | AST.TInt128 -> C.Int128Literal (Z.of_int64 value)
  | AST.TUInt128 -> C.UInt128Literal (Z.of_int64 value)
  | AST.TInt -> C.BigIntLiteral (Z.of_int64 value)
  | AST.TVar _ | AST.TInferenceVar _ ->
      C.PendingIntegerLiteral (value, C.checkedType typ)
  | _ -> Crash.crash "An integer literal has a non-integer type"
