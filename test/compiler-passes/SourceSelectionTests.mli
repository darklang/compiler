(* Test source selection against the host suite's prepared standard library. *)
val tests :
  Dark_compiler.CompilationContexts.stdlibResult ->
  TestFramework.unitTestCase list
