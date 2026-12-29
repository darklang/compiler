(* Timing fields store signed nanoseconds; accounting differences may be negative. *)
(*  CompilerOptions.ml - Define compilation options, reports, and timing records independently of backend implementation. *)
type passTiming = { pass : string; elapsed : int64 }

(*  Recorder for compiler pass timings *)
type passTimingRecorder = passTiming -> unit

(*  Result of execution with timing *)
type executionOutput = {
  exitCode : int;
  stdout : string;
  stderr : string;
  runtimeTime : int64;
}

(*  Finite stdin supplied to a captured native execution. *)
type executionInput = Closed | Bytes of bytes

(*  Compilation mode for labeling and test behavior *)
type compileMode = FullProgram | TestExpression
type nativeLayoutProbe = NoNativeLayoutProbe | RootWord | TupleWords

(*  Shared compiler warning settings. *)
let defaultWarningSettings : AST.warningSettings = AST.defaultWarningSettings

(*  Result of compilation with timing *)
type compileReport = {
  target : Platform.target;
  result : (bytes, string) result;
  compileTime : int64;
}

(*  Compiler options for controlling optimization behavior *)
type compilerOptions = {
  (*  Disable free list memory reuse (always bump allocate) *)
  disableFreeList : bool;
  (*  Disable high-level SSA optimizations (constant folding, propagation, etc.) *)
  disableSSAOpt : bool;
  (*  Disable ANF constant folding (includes algebraic identities and constant branches) *)
  disableSSAConstFolding : bool;
  (*  Disable ANF constant propagation *)
  disableSSAConstProp : bool;
  (*  Disable ANF copy propagation *)
  disableSSACopyProp : bool;
  (*  Disable ANF dead code elimination *)
  disableSSADCE : bool;
  (*  Disable ANF strength reduction (pow2 mul/div/mod) *)
  disableSSAStrengthReduction : bool;
  (*  Disable ANF function inlining *)
  disableInlining : bool;
  (*  Disable tail call optimization *)
  disableTCO : bool;
  (*  Disable MIR-level optimizations (DCE, copy/constant propagation on SSA) *)
  disableMIROpt : bool;
  (*  Disable MIR sparse conditional simplification *)
  disableMIRSCCP : bool;
  (*  Disable MIR common subexpression elimination *)
  disableMIRCSE : bool;
  (*  Disable MIR dead code elimination *)
  disableMIRDCE : bool;
  (*  Disable MIR loop-invariant code motion *)
  disableMIRLICM : bool;
  (*  Disable LIR-level optimizations (peephole optimizations) *)
  disableLIROpt : bool;
  (*  Disable LIR peephole optimizations *)
  disableLIRPeephole : bool;
  (*  Disable function tree shaking (pruning unused stdlib/user functions) *)
  disableFunctionTreeShaking : bool;
  (*  Enable leak checking (debug only) *)
  enableLeakCheck : bool;
  (*  Write a profile to this directory when the executable runs (x86-64) *)
  profile : string option;
  (*  Test-only observation of the source value before semantic printing. *)
  nativeLayoutProbe : nativeLayoutProbe;
  (*  Warning compatibility settings passed into type checking *)
  warnings : AST.warningSettings;
  (*  Dump ANF representations to stdout *)
  dumpSSA : bool;
  (*  Dump MIR representations to stdout *)
  dumpMIR : bool;
  (*  Dump LIR representations to stdout (before and after register allocation) *)
  dumpLIR : bool;
  (*  Restrict IR dumps to function names containing this text. *)
  dumpFunction : string option;
  (*  Emit only function and instruction counts for selected IR dumps. *)
  dumpIRSummary : bool;
}

(*  Default compiler options *)
let defaultOptions : compilerOptions =
  {
    disableFreeList = false;
    disableSSAOpt = false;
    disableSSAConstFolding = false;
    disableSSAConstProp = false;
    disableSSACopyProp = false;
    disableSSADCE = false;
    disableSSAStrengthReduction = false;
    disableInlining = false;
    disableTCO = false;
    disableMIROpt = false;
    disableMIRSCCP = false;
    disableMIRCSE = false;
    disableMIRDCE = false;
    disableMIRLICM = false;
    disableLIROpt = false;
    disableLIRPeephole = false;
    disableFunctionTreeShaking = false;
    enableLeakCheck = false;
    profile = None;
    nativeLayoutProbe = NoNativeLayoutProbe;
    warnings = AST.defaultWarningSettings;
    dumpSSA = false;
    dumpMIR = false;
    dumpLIR = false;
    dumpFunction = None;
    dumpIRSummary = false;
  }

type codegenFunctionMetric = {
  functionName : string;
  elapsed : int64;
  lirInstructionCount : int;
  symbolicInstructionCount : int;
}

(*  Aggregate cost of expanding one LIR opcode across freshly generated ARM64 *)
(*  functions. Symbolic instructions are counted before function peepholing. *)
type codegenLirOpMetric = {
  functionName : string;
  opcode : string;
  detail : string;
  occurrences : int;
  symbolicInstructionCount : int;
  elapsed : int64;
}
