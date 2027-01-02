(* MIRIntegerFacts.mli - Signed order and known bits on a control-flow edge. *)
val ordered :
  bool ->
  MIR.binOp ->
  MIR.operand ->
  MIR.operand ->
  (MIR.operand * MIR.operand * bool) option

val strictUpperBound :
  bool ->
  MIR.binOp ->
  MIR.operand ->
  MIR.operand ->
  (MIR.vReg * MIR.operand) option

val incomingMask :
  MIR.cfg ->
  MIR.label list MIR.LabelMap.t ->
  MIR.label ->
  (MIR.vReg * int64 * bool) option

val constantStep :
  MIR.binOp -> MIR.operand -> MIR.operand -> (MIR.vReg * int64) option

val positivePowerOfTwo : int64 -> bool
val exactShift : int64 -> int64 -> int64 option
