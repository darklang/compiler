(* ARMv7.mli - A32 instruction words and a label-resolving assembler. *)
type cond = int

val eq : cond
val ne : cond
val cs : cond
val cc : cond
val mi : cond
val pl : cond
val lt : cond
val al : cond

type target = Code of string | Data of int | Bss of int
type part = Full | Page | PageOff

type item =
  | Word of int
  | Label of string
  | Branch of cond * bool * string
  | Address of int * target * part
  | AddressAfter of int * int  (** rd = the address past the next n items *)

val isImmediate : int -> bool
val opAnd : int
val opEor : int
val opSub : int
val opRsb : int
val opAdd : int
val opAdc : int
val opSbc : int
val opRsc : int
val opTst : int
val opCmp : int
val opCmn : int
val opOrr : int
val opMov : int
val opBic : int
val opMvn : int
val lsl_ : int
val lsr_ : int
val asr_ : int
val dpImm : ?c:cond -> ?s:bool -> int -> int -> int -> int -> item

val dpReg :
  ?c:cond ->
  ?s:bool ->
  ?shift:int ->
  ?amount:int ->
  int ->
  int ->
  int ->
  int ->
  item

val dpRegShiftReg :
  ?c:cond -> ?s:bool -> int -> int -> int -> int -> int -> int -> item

val movReg : ?c:cond -> int -> int -> item
val movImm : ?c:cond -> int -> int -> item
val mvnImm : ?c:cond -> int -> int -> item
val movw : ?c:cond -> int -> int -> item
val movt : ?c:cond -> int -> int -> item
val loadConst : ?c:cond -> int -> int -> item list
val addConst : ?s:bool -> int -> int -> int -> int -> item list
val ldr : ?c:cond -> int -> int -> int -> item
val str : ?c:cond -> int -> int -> int -> item
val ldrb : int -> int -> int -> item
val strb : int -> int -> int -> item
val ldrd : int -> int -> int -> item
val strd : int -> int -> int -> item
val push : int list -> item
val pop : int list -> item
val mul : int -> int -> int -> item
val mla : int -> int -> int -> int -> item
val umull : int -> int -> int -> int -> item
val udiv : int -> int -> int -> item
val bx : int -> item
val clz : ?c:cond -> int -> int -> item
val svc : item
val mrsApsr : int -> item
val msrNzcvq : int -> item
val sxtb : int -> int -> item
val sxth : int -> int -> item
val uxtb : int -> int -> item
val uxth : int -> int -> item
val ubfx : int -> int -> int -> int -> item
val b : ?c:cond -> string -> item
val bl : string -> item
val vadd : int -> int -> int -> item
val vsub : int -> int -> int -> item
val vmul : int -> int -> int -> item
val vdiv : int -> int -> int -> item
val vfma : int -> int -> int -> item
val vneg : int -> int -> item
val vabs : int -> int -> item
val vsqrt : int -> int -> item
val vmovD : int -> int -> item
val vcmp : int -> int -> item
val vmrsApsr : item
val vmovToD : int -> int -> int -> item
val vmovFromD : int -> int -> int -> item
val vcnt8 : int -> int -> item
val vpaddlU : int -> int -> int -> item
val vmovToS : int -> int -> item
val vcvtF64S32 : int -> int -> item
val vcvtF64U32 : int -> int -> item
val vldr : int -> int -> int -> item
val vstr : int -> int -> int -> item
val vpushD : int -> item
val vpopD : int -> item

val assemble :
  int ->
  (int -> int -> int) ->
  (int -> int -> int) ->
  item list ->
  (bytes * int * int StringOrder.Map.t, string) result
