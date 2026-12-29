(* E2EFormat.mli - Parse unchanged source, expectations, options and scoped preambles. *)

type testStdin = Closed | Bytes of string
type outputMatch = NormalizedText | ExactBytes
type errorExpectation = AnyError | CompileError

type e2eTest = {
  name : string;
  upstreamTestName : string option;
  sourceLine : int;
  source : string;
  modulePath : string list;
  expectedValueExpr : string option;
  preamble : string;
  expectedStdout : string option;
  expectedStderr : string option;
  arguments : string list;
  environment : (string * string) list;
  stdin : testStdin;
  outputMatch : outputMatch;
  isolated : bool;
  expectedExitCode : int;
  errorExpectation : errorExpectation option;
  expectedErrorMessage : string option;
  skipReason : string option;
  compilerDisposition : Dark_compiler.CompilerAnnotations.disposition;
  disableFreeList : bool;
  disableSSAOpt : bool;
  disableSSAConstFolding : bool;
  disableSSAConstProp : bool;
  disableSSACopyProp : bool;
  disableSSADCE : bool;
  disableSSAStrengthReduction : bool;
  disableInlining : bool;
  disableTCO : bool;
  disableMIROpt : bool;
  disableMIRSCCP : bool;
  disableMIRCSE : bool;
  disableMIRDCE : bool;
  disableMIRLICM : bool;
  disableLIROpt : bool;
  disableLIRPeephole : bool;
  disableFunctionTreeShaking : bool;
  disableLeakCheck : bool;
  sourceFile : string;
  preambleNames : Dark_compiler.StringOrder.Set.t;
}

val parseE2ETestFile : string -> (e2eTest list, string) result
val parseE2ETest : string -> (e2eTest, string) result
