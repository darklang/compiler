(* LoopEntryReturn.ml - Separate a zero-trip argument return from the framed loop. *)
[@@@warning "-4"]

open LIR

type t = { test : physReg; result : physReg; blocks : basicBlock list }

(* Keep the allocator's register sets, but specialize the equality checks
   for both operands of every copy. *)
let rec contains (reg : physReg) = function
  | [] -> false
  | head :: tail -> reg = head || contains reg tail

let jumpsTo label = function Jump target -> target = label | _ -> false

(* Follow the scheduled copies backwards, including the allocator's cycle
   temporary. Restrict both operands to distinct register mappings. In
   particular, several LIR scratch registers alias R11 on x64. *)
let incomingArguments arch copies test result =
  let argument reg = contains reg RegisterAllocation.parameterRegs in
  let saved = RegisterPolicy.calleeSavedRegsFor arch in
  let copyReg reg = reg = X16 || argument reg || contains reg saved in
  let rec trace test result = function
    | [] when argument test && argument result -> Some (test, result)
    | Mov (Physical dest, Reg (Physical src)) :: rest
      when copyReg dest && copyReg src ->
        let before reg = if reg = dest then src else reg in
        trace (before test) (before result) rest
    | _ -> None
  in
  trace test result (List.rev copies)

(* Move the original test to a backedge just before the return. The entry
   falls through to the body after the prologue. Later iterations still
   test the updated register and exit through the ordinary epilogue. *)
let split arch (blocks : basicBlock list) =
  match blocks with
  | entry
    :: ({ instrs = []; terminator = BranchZero (Physical check, exit, body); _ }
        as header)
    :: (first :: _ as rest)
    when jumpsTo header.label entry.terminator && first.label = body ->
      let rec relocate rev = function
        | back :: ({ label; instrs; terminator = Ret } as ret) :: tail
          when jumpsTo header.label back.terminator && label = exit -> (
            let arguments =
              match instrs with
              | [ Mov (Physical X0, Reg (Physical result)) ] ->
                  incomingArguments arch entry.instrs check result
              | [] -> incomingArguments arch entry.instrs check X0
              | _ -> None
            in
            let jumpsToEntry block =
              List.mem entry.label
                (RegisterLiveness.getSuccessors block.terminator)
            in
            match arguments with
            | Some (test, result) when not (List.exists jumpsToEntry rest) ->
                let entry = { entry with terminator = Jump body } in
                let header =
                  {
                    header with
                    terminator = Branch (Physical check, body, exit);
                  }
                in
                let blocks =
                  entry :: List.rev_append rev (back :: header :: ret :: tail)
                in
                Some { test; result; blocks }
            | _ -> None)
        | block :: tail -> relocate (block :: rev) tail
        | [] -> None
      in
      relocate [] rest
  | _ -> None
