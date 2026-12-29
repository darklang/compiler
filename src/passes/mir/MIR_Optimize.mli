(* MIR_Optimize.mli - Schedule MIR simplification and optimization to a fixed point. *)
val optimizeCFGOnce :
  MIROptimizationFacts.optimizeOptions -> MIR.cfg -> MIR.cfg * bool

val optimizeCFGWithOptions :
  MIROptimizationFacts.optimizeOptions -> MIR.cfg -> MIR.cfg

val optimizeCFG : MIR.cfg -> MIR.cfg

val eliminateDeadCodeBeforePurity :
  MIROptimizationFacts.optimizeOptions -> MIR.functionDef -> MIR.functionDef

val optimizeFunctionWithOptions :
  MIROptimizationFacts.optimizeOptions -> MIR.functionDef -> MIR.functionDef

val optimizeFunctionWithCallFactsAndTickTrace :
  (string -> int64 -> unit) option ->
  SpecializationIdentity.FunctionSet.t ->
  MIROptimizationFacts.puritySummary FunctionIdMap.t ->
  MIROptimizationFacts.optimizeOptions ->
  MIR.functionDef ->
  MIR.functionDef

val optimizeFunction : MIR.functionDef -> MIR.functionDef
val sameReturnOperand : MIR.operand -> MIR.operand -> bool
val constantReturnOperand : MIR.functionDef -> MIR.operand option

val optimizeProgramWithOptions :
  MIROptimizationFacts.optimizeOptions -> MIR.program -> MIR.program

val optimizeProgramWithOptionsAndTrace :
  (string -> float -> unit) option ->
  MIROptimizationFacts.optimizeOptions ->
  MIR.program ->
  MIR.program

val optimizeProgram : MIR.program -> MIR.program
