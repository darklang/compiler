(* Share the identities of native function bodies between SSA and instruction selection. *)
let popCount64 = AST.namedFunctionId "Darklang.Stdlib.Int64.__popcount"
let trigFma = AST.namedFunctionId "Darklang.Stdlib.Math.__trigFma"

(* Preserve these calls and their signatures until the target is selected.
   A call-site pattern alone does not qualify: inlining such a wrapper can
   expose further optimizations, including calls to these intrinsics. *)
let hasNativeBody id = id = popCount64 || id = trigFma
