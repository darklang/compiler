(* ARMv7.ml - A32 instruction words and a label-resolving assembler for the
   ARMv7-A backend. Only the instructions the translator emits are encoded;
   every word is a 32-bit value held in an OCaml int. *)

[@@@warning "-4"]

type cond = int

let eq = 0x0
let ne = 0x1
let cs = 0x2
let cc = 0x3
let mi = 0x4
let pl = 0x5
let lt = 0xB
let al = 0xE

type target = Code of string | Data of int | Bss of int
type part = Full | Page | PageOff

type item =
  | Word of int
  | Label of string
  | Branch of cond * bool * string
  | Address of int * target * part
  | AddressAfter of int * int

let mask32 value = value land 0xFFFFFFFF

let rotl32 value amount =
  if amount = 0 then mask32 value
  else mask32 ((value lsl amount) lor (mask32 value lsr (32 - amount)))

(* A32 modified immediate: an 8-bit value rotated right by an even amount. *)
let encodeImmediate value =
  let value = mask32 value in
  let rec search rotation =
    if rotation = 16 then None
    else
      let unrotated = rotl32 value (2 * rotation) in
      if unrotated < 256 then Some ((rotation lsl 8) lor unrotated)
      else search (rotation + 1)
  in
  search 0

let isImmediate value = Option.is_some (encodeImmediate value)

(* Data-processing opcodes. *)
let opAnd = 0
let opEor = 1
let opSub = 2
let opRsb = 3
let opAdd = 4
let opAdc = 5
let opSbc = 6
let opRsc = 7
let opTst = 8
let opCmp = 10
let opCmn = 11
let opOrr = 12
let opMov = 13
let opBic = 14
let opMvn = 15

(* Shift types. *)
let lsl_ = 0
let lsr_ = 1
let asr_ = 2
let setsFlags op = op = opTst || op = opCmp || op = opCmn

let dpImm ?(c = al) ?(s = false) op rd rn value =
  match encodeImmediate value with
  | Some encoded ->
      Word
        ((c lsl 28) lor (1 lsl 25) lor (op lsl 21)
        lor (if s || setsFlags op then 1 lsl 20 else 0)
        lor (rn lsl 16) lor (rd lsl 12) lor encoded)
  | None ->
      Crash.crash
        (Printf.sprintf "ARMv7: immediate 0x%X is not encodable" value)

let dpReg ?(c = al) ?(s = false) ?(shift = lsl_) ?(amount = 0) op rd rn rm =
  Word
    ((c lsl 28) lor (op lsl 21)
    lor (if s || setsFlags op then 1 lsl 20 else 0)
    lor (rn lsl 16) lor (rd lsl 12)
    lor ((amount land 31) lsl 7)
    lor (shift lsl 5) lor rm)

let dpRegShiftReg ?(c = al) ?(s = false) op rd rn rm shift rs =
  Word
    ((c lsl 28) lor (op lsl 21)
    lor (if s then 1 lsl 20 else 0)
    lor (rn lsl 16) lor (rd lsl 12) lor (rs lsl 8) lor (shift lsl 5)
    lor (1 lsl 4) lor rm)

let movReg ?(c = al) rd rm = dpReg ~c opMov rd 0 rm
let movImm ?(c = al) rd value = dpImm ~c opMov rd 0 value
let mvnImm ?(c = al) rd value = dpImm ~c opMvn rd 0 value

let movw ?(c = al) rd value =
  Word
    ((c lsl 28) lor 0x03000000
    lor (((value lsr 12) land 0xF) lsl 16)
    lor (rd lsl 12) lor (value land 0xFFF))

let movt ?(c = al) rd value =
  Word
    ((c lsl 28) lor 0x03400000
    lor (((value lsr 12) land 0xF) lsl 16)
    lor (rd lsl 12) lor (value land 0xFFF))

(* Load a 32-bit constant in the fewest words. *)
let loadConst ?(c = al) rd value =
  let value = mask32 value in
  if isImmediate value then [ movImm ~c rd value ]
  else if isImmediate (mask32 (lnot value)) then
    [ mvnImm ~c rd (mask32 (lnot value)) ]
  else if value <= 0xFFFF then [ movw ~c rd value ]
  else [ movw ~c rd (value land 0xFFFF); movt ~c rd (value lsr 16) ]

(* rd = rn + value for any 32-bit value, using scratch when needed. *)
let addConst ?(s = false) rd rn value scratch =
  let value = mask32 value in
  if value = 0 && not s then if rd = rn then [] else [ movReg rd rn ]
  else if isImmediate value then [ dpImm ~s opAdd rd rn value ]
  else if isImmediate (mask32 (-value)) then
    [ dpImm ~s opSub rd rn (mask32 (-value)) ]
  else loadConst scratch value @ [ dpReg ~s opAdd rd rn scratch ]

let memImm ?(c = al) ~load ~byte rt rn offset =
  if offset < -4095 || offset > 4095 then
    Crash.crash (Printf.sprintf "ARMv7: memory offset %d out of range" offset);
  Word
    ((c lsl 28) lor 0x05000000
    lor (if offset >= 0 then 1 lsl 23 else 0)
    lor (if byte then 1 lsl 22 else 0)
    lor (if load then 1 lsl 20 else 0)
    lor (rn lsl 16) lor (rt lsl 12) lor abs offset)

let ldr ?(c = al) rt rn offset = memImm ~c ~load:true ~byte:false rt rn offset
let str ?(c = al) rt rn offset = memImm ~c ~load:false ~byte:false rt rn offset
let ldrb rt rn offset = memImm ~load:true ~byte:true rt rn offset
let strb rt rn offset = memImm ~load:false ~byte:true rt rn offset

let dual ~load rt rn offset =
  if offset < -255 || offset > 255 || rt land 1 = 1 then
    Crash.crash "ARMv7: invalid LDRD/STRD operands";
  let a = abs offset in
  Word
    ((al lsl 28) lor (1 lsl 24)
    lor (if offset >= 0 then 1 lsl 23 else 0)
    lor (1 lsl 22) lor (rn lsl 16) lor (rt lsl 12)
    lor ((a lsr 4) lsl 8)
    lor ((if load then 0xD else 0xF) lsl 4)
    lor (a land 0xF))

let ldrd rt rn offset = dual ~load:true rt rn offset
let strd rt rn offset = dual ~load:false rt rn offset

let push regs =
  Word (0xE92D0000 lor List.fold_left (fun acc r -> acc lor (1 lsl r)) 0 regs)

let pop regs =
  Word (0xE8BD0000 lor List.fold_left (fun acc r -> acc lor (1 lsl r)) 0 regs)

let mul rd rn rm = Word (0xE0000090 lor (rd lsl 16) lor (rm lsl 8) lor rn)

let mla rd rn rm ra =
  Word (0xE0200090 lor (rd lsl 16) lor (ra lsl 12) lor (rm lsl 8) lor rn)

let umull rdlo rdhi rn rm =
  Word (0xE0800090 lor (rdhi lsl 16) lor (rdlo lsl 12) lor (rm lsl 8) lor rn)

let udiv rd rn rm = Word (0xE730F010 lor (rd lsl 16) lor (rm lsl 8) lor rn)
let bx rm = Word (0xE12FFF10 lor rm)
let clz ?(c = al) rd rm = Word ((c lsl 28) lor 0x016F0F10 lor (rd lsl 12) lor rm)
let svc = Word 0xEF000000
let mrsApsr rd = Word (0xE10F0000 lor (rd lsl 12))
let msrNzcvq rn = Word (0xE128F000 lor rn)
let sxtb rd rm = Word (0xE6AF0070 lor (rd lsl 12) lor rm)
let sxth rd rm = Word (0xE6BF0070 lor (rd lsl 12) lor rm)
let uxtb rd rm = Word (0xE6EF0070 lor (rd lsl 12) lor rm)
let uxth rd rm = Word (0xE6FF0070 lor (rd lsl 12) lor rm)

let ubfx rd rn lsb width =
  Word
    (0xE7E00050 lor ((width - 1) lsl 16) lor (rd lsl 12) lor (lsb lsl 7) lor rn)

let b ?(c = al) label = Branch (c, false, label)
let bl label = Branch (al, true, label)

(* VFP/NEON double-register forms. A D register number d splits into Vd =
   d land 15 and D = d lsr 4. *)
let dField d shiftLow shiftHigh =
  ((d land 15) lsl shiftLow) lor ((d lsr 4) lsl shiftHigh)

let vfp3 base dd dn dm =
  Word (base lor dField dd 12 22 lor dField dn 16 7 lor dField dm 0 5)

let vadd dd dn dm = vfp3 0xEE300B00 dd dn dm
let vsub dd dn dm = vfp3 0xEE300B40 dd dn dm
let vmul dd dn dm = vfp3 0xEE200B00 dd dn dm
let vdiv dd dn dm = vfp3 0xEE800B00 dd dn dm
let vfma dd dn dm = vfp3 0xEEA00B00 dd dn dm
let vfp2 base dd dm = Word (base lor dField dd 12 22 lor dField dm 0 5)
let vneg dd dm = vfp2 0xEEB10B40 dd dm
let vabs dd dm = vfp2 0xEEB00BC0 dd dm
let vsqrt dd dm = vfp2 0xEEB10BC0 dd dm
let vmovD dd dm = vfp2 0xEEB00B40 dd dm
let vcmp dd dm = vfp2 0xEEB40B40 dd dm
let vmrsApsr = Word 0xEEF1FA10

let vmovToD dm rt rt2 =
  Word (0xEC400B10 lor (rt2 lsl 16) lor (rt lsl 12) lor dField dm 0 5)

let vmovFromD rt rt2 dm =
  Word (0xEC500B10 lor (rt2 lsl 16) lor (rt lsl 12) lor dField dm 0 5)

let vcnt8 dd dm = vfp2 0xF3B00500 dd dm
let vpaddlU size dd dm = vfp2 (0xF3B00280 lor (size lsl 18)) dd dm

(* Single-precision register s: Vx = s lsr 1, low bit separate. *)
let vmovToS s rt =
  Word (0xEE000A10 lor ((s lsr 1) lsl 16) lor (rt lsl 12) lor ((s land 1) lsl 7))

let vcvtF64S32 dd s =
  Word (0xEEB80BC0 lor dField dd 12 22 lor (s lsr 1) lor ((s land 1) lsl 5))

let vcvtF64U32 dd s =
  Word (0xEEB80B40 lor dField dd 12 22 lor (s lsr 1) lor ((s land 1) lsl 5))

let vmem ~load dd rn offset =
  if offset < -1020 || offset > 1020 || offset land 3 <> 0 then
    Crash.crash "ARMv7: VFP offset out of range";
  Word
    ((if load then 0xED100B00 else 0xED000B00)
    lor (if offset >= 0 then 1 lsl 23 else 0)
    lor dField dd 12 22 lor (rn lsl 16)
    lor (abs offset / 4))

let vldr dd rn offset = vmem ~load:true dd rn offset
let vstr dd rn offset = vmem ~load:false dd rn offset
let vpushD d = Word (0xED2D0B02 lor dField d 12 22)
let vpopD d = Word (0xECBD0B02 lor dField d 12 22)

(* Lay out items from [base] and encode them. Data and Bss offsets are
   placed by [dataAddress] and [bssAddress] from the end of the code. A branch
   beyond B's +-32 MiB goes through ip (movw/movt, then bx or blx); sizes are
   relaxed until no branch is out of range. *)
let assemble base dataAddress bssAddress items =
  let items = Array.of_list items in
  let count = Array.length items in
  let long = Array.make count false in
  let offsets = Array.make (count + 1) 0 in
  let itemSize index =
    match items.(index) with
    | Label _ -> 0
    | Word _ | AddressAfter _ -> 4
    | Branch _ -> if long.(index) then 12 else 4
    | Address _ -> 8
  in
  let layout () =
    let labels = ref StringOrder.Map.empty in
    for index = 0 to count - 1 do
      (match items.(index) with
      | Label name ->
          labels := StringOrder.Map.add name (base + offsets.(index)) !labels
      | _ -> ());
      offsets.(index + 1) <- offsets.(index) + itemSize index
    done;
    !labels
  in
  let inRange delta = delta >= -0x800000 && delta < 0x800000 in
  let rec relax () =
    let labels = layout () in
    let grew = ref false in
    Array.iteri
      (fun index item ->
        match item with
        | Branch (_, _, name) when not long.(index) -> (
            match StringOrder.Map.find_opt name labels with
            | Some address
              when not
                     (inRange ((address - (base + offsets.(index) + 8)) asr 2))
              ->
                long.(index) <- true;
                grew := true
            | _ -> ())
        | _ -> ())
      items;
    if !grew then relax () else labels
  in
  let labels = relax () in
  let size = offsets.(count) in
  let resolve = function
    | Code name -> (
        match StringOrder.Map.find_opt name labels with
        | Some address -> Ok address
        | None -> Error ("ARMv7: undefined label " ^ name))
    | Data offset -> Ok (dataAddress (base + size) offset)
    | Bss offset -> Ok (bssAddress (base + size) offset)
  in
  let bytes = Bytes.create size in
  let put offset word =
    Bytes.set_int32_le bytes offset (Int32.of_int (mask32 word))
  in
  let putItem offset = function
    | Word word -> put offset word
    | _ -> Crash.crash "ARMv7: expected a word"
  in
  let rec emit index =
    if index = count then Ok (bytes, base + size, labels)
    else
      let offset = offsets.(index) in
      match items.(index) with
      | Label _ -> emit (index + 1)
      | Word word ->
          put offset word;
          emit (index + 1)
      | AddressAfter (rd, skipped) ->
          let target = offsets.(index + 1 + skipped) in
          putItem offset (dpImm opAdd rd 15 (target - (offset + 8)));
          emit (index + 1)
      | Branch (c, link, name) -> (
          match resolve (Code name) with
          | Error e -> Error e
          | Ok address ->
              (if long.(index) then (
                 putItem offset (movw ~c 12 (address land 0xFFFF));
                 putItem (offset + 4) (movt ~c 12 (address lsr 16));
                 put (offset + 8)
                   ((c lsl 28) lor if link then 0x012FFF3C else 0x012FFF1C))
               else
                 let delta = (address - (base + offset + 8)) asr 2 in
                 put offset
                   ((c lsl 28) lor 0x0A000000
                   lor (if link then 0x01000000 else 0)
                   lor (delta land 0xFFFFFF)));
              emit (index + 1))
      | Address (rd, target, part) -> (
          match resolve target with
          | Error e -> Error e
          | Ok address ->
              let value =
                match part with
                | Full -> address
                | Page -> address land lnot 0xFFF
                | PageOff -> address land 0xFFF
              in
              putItem offset (movw rd (value land 0xFFFF));
              putItem (offset + 4) (movt rd (value lsr 16));
              emit (index + 1))
  in
  emit 0
