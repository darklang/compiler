(* MIRGraphAnalysis.ml - Analyze MIR control-flow edges, dominance and register uses. *)
[@@@warning "-4"]

open MIR
module F = MIROptimizationFacts
module LM = LabelMap
module VS = VRegSet

type predecessors = label list LM.t
type dominators = label LM.t

(*
   Get successor labels of a block
*)
let getSuccessors (block : basicBlock) =
  match block.terminator with
  | Ret _ -> []
  | Jump label -> [ label ]
  | Branch (_, yes, no) -> [ yes; no ]

(*
   Build predecessors map from CFG
   Add edges from terminator
*)
let buildPredecessors (cfg : cfg) =
  let edge from target predecessors =
    LM.add target
      (from :: Option.value ~default:[] (LM.find_opt target predecessors))
      predecessors
  in
  LM.fold
    (fun label block predecessors ->
      match block.terminator with
      | Ret _ -> predecessors
      | Jump target -> edge label target predecessors
      | Branch (_, yes, no) -> edge label no (edge label yes predecessors))
    cfg.blocks LM.empty

module Dominators = ControlFlowDominators.Make (LM)

let computeDominators (cfg : cfg) predecessors =
  Dominators.compute ~entry:cfg.entry ~successors:getSuccessors cfg.blocks
    predecessors

let buildDomTree = Dominators.tree

let getBlockDefs (block : basicBlock) =
  List.fold_left
    (fun defs instruction ->
      match F.getInstrDest instruction with
      | None -> defs
      | Some dest -> VS.add dest defs)
    VS.empty block.instrs

(*
   Extract VRegs used in an operand
*)
let getOperandUses = function Register reg -> VS.singleton reg | _ -> VS.empty

(*
   Get all variables used (read) in a basic block
   Returns set of VRegs that are read in the block
   No operand uses
   Also include uses in terminator
*)
let getBlockUses (block : basicBlock) =
  let uses =
    List.fold_left
      (fun uses instruction ->
        match instruction with
        | RuntimeErrorString value -> VS.union uses (getOperandUses value)
        | _ -> VS.union uses (F.getInstrUses instruction))
      VS.empty block.instrs
  in
  VS.union uses (F.getTerminatorUses block.terminator)
