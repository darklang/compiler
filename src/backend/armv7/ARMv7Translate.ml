(* ARMv7Translate.ml - Lower the ARM64 backend's final symbolic instructions
   to A32 code for 32-bit Linux.

   Every ARM64 register X0..X30 and SP lives in an eight-byte slot of a
   register file in .bss (low word first), so each 64-bit value keeps its
   ARM64 meaning and heap layouts do not change; pointers occupy the low word.
   r11 holds the register file's address and r10 the NZCV flags of the last
   ARM64 compare. ARM64 D0..D31 map directly onto VFP D0..D31. Calls store
   the A32 return address in X30's slot, so frames, closures and RET work as
   on ARM64. Linux arm64 syscalls are renumbered to their EABI equivalents. *)
[@@@warning "-4"]

module S = Symbolic
module A = ARMv7

let rf = 11
let flags = 10
let scratch = 12

type regMode = SpMode | ZeroMode

let slot reg = 8 * Int32.to_int (ARM64_Encoding.encodeReg reg)

(* SP always holds an address, so only its low word is kept, in r9. *)
let spReg = 9
let isZero mode reg = mode = ZeroMode && reg = S.SP
let dreg freg = Int32.to_int (ARM64_Encoding.encodeFReg freg)

(* Load register [reg] into the even/odd pair [lo]. *)
let load mode reg lo =
  if isZero mode reg then [ A.movImm lo 0; A.movImm (lo + 1) 0 ]
  else if reg = S.SP then [ A.movReg lo spReg; A.movImm (lo + 1) 0 ]
  else [ A.ldrd lo rf (slot reg) ]

let loadLow mode reg rd =
  if isZero mode reg then [ A.movImm rd 0 ]
  else if reg = S.SP then [ A.movReg rd spReg ]
  else [ A.ldr rd rf (slot reg) ]

let store mode reg lo =
  if isZero mode reg then []
  else if reg = S.SP then [ A.movReg spReg lo ]
  else [ A.strd lo rf (slot reg) ]

let storeLow reg rd =
  if reg = S.SP then [ A.movReg spReg rd ] else [ A.str rd rf (slot reg) ]

let condCode = function
  | S.EQ -> 0x0
  | S.NE -> 0x1
  | S.HS -> 0x2
  | S.LO -> 0x3
  | S.HI -> 0x8
  | S.LS -> 0x9
  | S.GE -> 0xA
  | S.LT -> 0xB
  | S.GT -> 0xC
  | S.LE -> 0xD

let restoreFlags = A.msrNzcvq flags
let udivLabel = "__armv7_udiv64"
let sdivLabel = "__armv7_sdiv64"
let clockLabel = "__armv7_clock"
let intToFloatLabel = "__armv7_int_to_float"
let floatToIntLabel = "__armv7_float_to_int"
let stackFaultLabel = "__armv7_stack_fault"

(* Flags of the 64-bit subtraction (r0:r1) - (r2:r3), saved in r10. *)
let compare64 =
  [
    A.dpReg ~s:true A.opSub 4 0 2;
    A.dpReg ~s:true A.opSbc 5 1 3;
    A.mrsApsr flags;
    A.dpReg A.opOrr 4 4 5;
    A.dpImm A.opCmp 0 4 0;
    A.dpImm A.opBic flags flags 0x40000000;
    A.dpImm ~c:A.eq A.opOrr flags flags 0x40000000;
  ]

(* 64-bit shifts of (lo, hi) by register [n] (0..63), using [t]. *)
let shiftLeft lo hi n t =
  [
    A.dpImm ~s:true A.opSub t n 32;
    A.dpRegShiftReg ~c:A.pl A.opMov hi 0 lo A.lsl_ t;
    A.movImm ~c:A.pl lo 0;
    A.dpImm ~c:A.mi A.opRsb t n 32;
    A.dpRegShiftReg ~c:A.mi A.opMov hi 0 hi A.lsl_ n;
    A.dpRegShiftReg ~c:A.mi A.opOrr hi hi lo A.lsr_ t;
    A.dpRegShiftReg ~c:A.mi A.opMov lo 0 lo A.lsl_ n;
  ]

let shiftRight ~arithmetic lo hi n t =
  let kind = if arithmetic then A.asr_ else A.lsr_ in
  [
    A.dpImm ~s:true A.opSub t n 32;
    A.dpRegShiftReg ~c:A.pl A.opMov lo 0 hi kind t;
    (if arithmetic then A.dpReg ~c:A.pl A.opMov hi 0 hi ~shift:A.asr_ ~amount:31
     else A.movImm ~c:A.pl hi 0);
    A.dpImm ~c:A.mi A.opRsb t n 32;
    A.dpRegShiftReg ~c:A.mi A.opMov lo 0 lo A.lsr_ n;
    A.dpRegShiftReg ~c:A.mi A.opOrr lo lo hi A.lsl_ t;
    A.dpRegShiftReg ~c:A.mi A.opMov hi 0 hi kind n;
  ]

(* Constant shifts of the pair (lo, lo+1) in place. *)
let shiftLeftConst lo k =
  let hi = lo + 1 in
  let k = k land 63 in
  if k = 0 then []
  else if k < 32 then
    [
      A.dpReg A.opMov hi 0 hi ~shift:A.lsl_ ~amount:k;
      A.dpReg A.opOrr hi hi lo ~shift:A.lsr_ ~amount:(32 - k);
      A.dpReg A.opMov lo 0 lo ~shift:A.lsl_ ~amount:k;
    ]
  else if k = 32 then [ A.movReg hi lo; A.movImm lo 0 ]
  else [ A.dpReg A.opMov hi 0 lo ~shift:A.lsl_ ~amount:(k - 32); A.movImm lo 0 ]

let shiftRightConst ~arithmetic lo k =
  let hi = lo + 1 in
  let kind = if arithmetic then A.asr_ else A.lsr_ in
  let fill =
    if arithmetic then A.dpReg A.opMov hi 0 hi ~shift:A.asr_ ~amount:31
    else A.movImm hi 0
  in
  let k = k land 63 in
  if k = 0 then []
  else if k < 32 then
    [
      A.dpReg A.opMov lo 0 lo ~shift:A.lsr_ ~amount:k;
      A.dpReg A.opOrr lo lo hi ~shift:A.lsl_ ~amount:(32 - k);
      A.dpReg A.opMov hi 0 hi ~shift:kind ~amount:k;
    ]
  else if k = 32 then [ A.movReg lo hi; fill ]
  else [ A.dpReg A.opMov lo 0 hi ~shift:kind ~amount:(k - 32); fill ]

let extend ext lo =
  let hi = lo + 1 in
  match ext with
  | ARM64.ExtendUXTB -> [ A.uxtb lo lo; A.movImm hi 0 ]
  | ARM64.ExtendUXTH -> [ A.uxth lo lo; A.movImm hi 0 ]
  | ARM64.ExtendUXTW -> [ A.movImm hi 0 ]
  | ARM64.ExtendSXTB ->
      [ A.sxtb lo lo; A.dpReg A.opMov hi 0 lo ~shift:A.asr_ ~amount:31 ]
  | ARM64.ExtendSXTH ->
      [ A.sxth lo lo; A.dpReg A.opMov hi 0 lo ~shift:A.asr_ ~amount:31 ]
  | ARM64.ExtendSXTW -> [ A.dpReg A.opMov hi 0 lo ~shift:A.asr_ ~amount:31 ]

(* (r0:r1) op= (r2:r3) *)
let add64 = [ A.dpReg ~s:true A.opAdd 0 0 2; A.dpReg A.opAdc 1 1 3 ]
let sub64 = [ A.dpReg ~s:true A.opSub 0 0 2; A.dpReg A.opSbc 1 1 3 ]

let loadConst64 lo value =
  A.loadConst lo (Int64.to_int (Int64.logand value 0xFFFFFFFFL))
  @ A.loadConst (lo + 1) (Int64.to_int (Int64.shift_right_logical value 32))

(* (r0:r1) * (r2:r3) -> r4:r5 *)
let mul64 = [ A.umull 4 5 0 2; A.mla 5 0 3 5; A.mla 5 1 2 5 ]

(* An address register [rd] holding base + offset; returns the instructions
   and the remaining small offset to use. *)
let address base offset limit =
  if offset >= -limit && offset <= limit then
    if base = S.SP then ([], spReg, offset)
    else (loadLow SpMode base 4, 4, offset)
  else (loadLow SpMode base 4 @ A.addConst 4 4 offset scratch, 4, 0)

let load64From rd offset lo =
  [ A.ldr lo rd offset; A.ldr (lo + 1) rd (offset + 4) ]

let store64To rd offset lo =
  [ A.str lo rd offset; A.str (lo + 1) rd (offset + 4) ]

let andWord rd value =
  let value = value land 0xFFFFFFFF in
  if value = 0xFFFFFFFF then []
  else if value = 0 then [ A.movImm rd 0 ]
  else if A.isImmediate value then [ A.dpImm A.opAnd rd rd value ]
  else if A.isImmediate (lnot value land 0xFFFFFFFF) then
    [ A.dpImm A.opBic rd rd (lnot value land 0xFFFFFFFF) ]
  else A.loadConst scratch value @ [ A.dpReg A.opAnd rd rd scratch ]

(* Linux arm64 syscall numbers and their 32-bit ARM EABI equivalents. *)
let eabiSyscall = function
  | 17 -> Some 183 (* getcwd *)
  | 19 -> Some 356 (* eventfd2 *)
  | 23 -> Some 41 (* dup *)
  | 24 -> Some 358 (* dup3 *)
  | 25 -> Some 221 (* fcntl64 *)
  | 26 -> Some 360 (* inotify_init1 *)
  | 27 -> Some 317 (* inotify_add_watch *)
  | 29 -> Some 54 (* ioctl *)
  | 32 -> Some 143 (* flock *)
  | 34 -> Some 323 (* mkdirat *)
  | 35 -> Some 328 (* unlinkat *)
  | 36 -> Some 331 (* symlinkat *)
  | 37 -> Some 330 (* linkat *)
  | 38 -> Some 329 (* renameat *)
  | 48 -> Some 334 (* faccessat *)
  | 49 -> Some 12 (* chdir *)
  | 50 -> Some 133 (* fchdir *)
  | 52 -> Some 94 (* fchmod *)
  | 53 -> Some 333 (* fchmodat *)
  | 56 -> Some 322 (* openat *)
  | 57 -> Some 6 (* close *)
  | 59 -> Some 359 (* pipe2 *)
  | 61 -> Some 217 (* getdents64 *)
  | 63 -> Some 3 (* read *)
  | 64 -> Some 4 (* write *)
  | 73 -> Some 414 (* ppoll_time64 *)
  | 78 -> Some 332 (* readlinkat *)
  | 88 -> Some 412 (* utimensat_time64 *)
  | 93 -> Some 1 (* exit *)
  | 94 -> Some 248 (* exit_group *)
  | 98 -> Some 422 (* futex_time64 *)
  | 113 -> Some 403 (* clock_gettime64 *)
  | 115 -> Some 407 (* clock_nanosleep_time64 *)
  | 123 -> Some 242 (* sched_getaffinity *)
  | 124 -> Some 158 (* sched_yield *)
  | 129 -> Some 37 (* kill *)
  | 135 -> Some 175 (* rt_sigprocmask *)
  | 136 -> Some 176 (* rt_sigpending *)
  | 137 -> Some 421 (* rt_sigtimedwait_time64 *)
  | 139 -> Some 173 (* rt_sigreturn *)
  | 157 -> Some 66 (* setsid *)
  | 160 -> Some 122 (* uname *)
  | 167 -> Some 172 (* prctl *)
  | 172 -> Some 20 (* getpid *)
  | 173 -> Some 64 (* getppid *)
  | 174 -> Some 199 (* getuid32 *)
  | 178 -> Some 224 (* gettid *)
  | 198 -> Some 281 (* socket *)
  | 199 -> Some 288 (* socketpair *)
  | 200 -> Some 282 (* bind *)
  | 201 -> Some 284 (* listen *)
  | 202 -> Some 285 (* accept *)
  | 203 -> Some 283 (* connect *)
  | 204 -> Some 286 (* getsockname *)
  | 205 -> Some 287 (* getpeername *)
  | 206 -> Some 290 (* sendto *)
  | 207 -> Some 292 (* recvfrom *)
  | 208 -> Some 294 (* setsockopt *)
  | 209 -> Some 295 (* getsockopt *)
  | 210 -> Some 293 (* shutdown *)
  | 211 -> Some 296 (* sendmsg *)
  | 212 -> Some 297 (* recvmsg *)
  | 215 -> Some 91 (* munmap *)
  | 220 -> Some 120 (* clone *)
  | 221 -> Some 11 (* execve *)
  | 222 -> Some 192 (* mmap2 *)
  | 226 -> Some 125 (* mprotect *)
  | 233 -> Some 220 (* madvise *)
  | 242 -> Some 366 (* accept4 *)
  | 260 -> Some 114 (* wait4 *)
  | 276 -> Some 382 (* renameat2 *)
  | 278 -> Some 384 (* getrandom *)
  | 281 -> Some 387 (* execveat *)
  | 285 -> Some 391 (* copy_file_range *)
  | 291 -> Some 397 (* statx *)
  | 434 -> Some 434 (* pidfd_open *)
  | 436 -> Some 436 (* close_range *)
  | 452 -> Some 452 (* fchmodat2 *)
  | _ -> None

let storeResult = [ A.strd 0 rf 0 ]

(* Sign-extend only errno results so addresses above 2 GiB stay positive. *)
let widenResult =
  [ A.movImm 1 0; A.dpImm A.opCmn 0 0 0x1000; A.mvnImm ~c:A.cs 1 0 ]

(* struct stat64 of 32-bit ARM, rewritten in place of the ARM64 struct stat:
   (ARM64 offset, stat64 offset), None for padding and the high words of the
   32-bit times. *)
let statFields =
  [
    (0, Some 0);
    (4, Some 4);
    (8, Some 96);
    (12, Some 100);
    (16, Some 16);
    (20, Some 20);
    (24, Some 24);
    (28, Some 28);
    (32, Some 32);
    (36, Some 36);
    (40, None);
    (44, None);
    (48, Some 48);
    (52, Some 52);
    (56, Some 56);
    (60, None);
    (64, Some 64);
    (68, Some 68);
    (72, Some 72);
    (76, None);
    (80, Some 76);
    (84, None);
    (88, Some 80);
    (92, None);
    (96, Some 84);
    (100, None);
    (104, Some 88);
    (108, None);
    (112, Some 92);
    (116, None);
    (120, None);
    (124, None);
  ]

let statFromStat64 dst =
  A.movImm 5 0
  :: List.concat_map
       (fun (offset, source) ->
         match source with
         | Some source -> [ A.ldr 4 13 source; A.str 4 dst offset ]
         | None -> [ A.str 5 dst offset ])
       statFields

(* Rewrite a NULL-terminated array of eight-byte pointers at [base] as
   four-byte pointers, in place. *)
let narrowPointers base label =
  [
    A.movReg 6 base;
    A.movReg scratch base;
    A.Label label;
    A.ldr 8 6 0;
    A.dpImm A.opAdd 6 6 8;
    A.str 8 scratch 0;
    A.dpImm A.opAdd scratch scratch 4;
    A.dpImm A.opCmp 0 8 0;
    A.b ~c:A.ne label;
  ]

let syscall ~word number =
  let args = List.concat (List.init 6 (fun i -> [ A.ldr i rf (8 * i) ])) in
  let call eabi = A.loadConst 7 eabi @ [ A.svc ] in
  let label name = Printf.sprintf "__armv7_sys%d_%s" word name in
  let succeed = [ A.movImm 0 0; A.movImm 1 0 ] @ storeResult in
  match number with
  | 132 ->
      (* sigaltstack: {ss_sp, ss_flags, ss_size} in its 32-bit layout. Only
         startup sets one; nothing asks for the old one. *)
      [
        A.ldr 0 rf 0;
        A.dpImm A.opCmp 0 0 0;
        A.b ~c:A.eq (label "skip");
        A.dpImm A.opSub 13 13 16;
        A.ldr 4 0 0;
        A.str 4 13 0;
        A.ldr 4 0 8;
        A.str 4 13 4;
        A.ldr 4 0 16;
        A.str 4 13 8;
        A.movReg 0 13;
        A.movImm 1 0;
      ]
      @ call 186
      @ [ A.dpImm A.opAdd 13 13 16 ]
      @ widenResult @ storeResult
      @ [ A.b (label "done"); A.Label (label "skip") ]
      @ succeed
      @ [ A.Label (label "done") ]
  | 134 ->
      (* rt_sigaction: {handler, flags, restorer, mask} in its 32-bit layout.
         The ARM64 stack-overflow handler is replaced by an A32 one. *)
      [
        A.ldr 1 rf 8;
        A.dpImm A.opCmp 0 1 0;
        A.b ~c:A.eq (label "skip");
        A.ldr 4 1 0;
        A.dpImm A.opCmp 0 4 1;
        A.b ~c:0x9 (label "handler");
        A.Address (4, A.Code stackFaultLabel, A.Full);
        A.Label (label "handler");
        A.dpImm A.opSub 13 13 24;
        A.str 4 13 0;
        A.ldr 5 1 8;
        A.dpImm A.opBic 5 5 0x04000000;
        A.str 5 13 4;
        A.movImm 5 0;
        A.str 5 13 8;
        A.ldr 5 1 24;
        A.str 5 13 12;
        A.ldr 5 1 28;
        A.str 5 13 16;
        A.ldr 0 rf 0;
        A.movReg 1 13;
        A.movImm 2 0;
        A.movImm 3 8;
      ]
      @ call 174
      @ [ A.dpImm A.opAdd 13 13 24 ]
      @ widenResult @ storeResult
      @ [ A.b (label "done"); A.Label (label "skip") ]
      @ succeed
      @ [ A.Label (label "done") ]
  | 208 ->
      (* setsockopt: SO_RCVTIMEO/SO_SNDTIMEO take a 32-bit timeval. *)
      args
      @ [
          A.dpImm A.opSub 13 13 8;
          A.dpImm A.opCmp 0 1 1;
          A.b ~c:A.ne (label "go");
          A.dpImm A.opCmp 0 2 20;
          A.dpImm ~c:A.ne A.opCmp 0 2 21;
          A.b ~c:A.ne (label "go");
          A.ldr 6 3 0;
          A.str 6 13 0;
          A.ldr 6 3 8;
          A.str 6 13 4;
          A.movReg 3 13;
          A.movImm 4 8;
          A.Label (label "go");
        ]
      @ call 294
      @ [ A.dpImm A.opAdd 13 13 8 ]
      @ widenResult @ storeResult
  | 221 ->
      (* execve: argv and envp are arrays of eight-byte pointers. *)
      args
      @ narrowPointers 1 (label "argv")
      @ narrowPointers 2 (label "envp")
      @ call 11 @ widenResult @ storeResult
  | (79 | 80) as stat ->
      (* fstatat64/fstat64 fill a stat64, converted to the ARM64 layout *)
      let buffer = if stat = 79 then 2 else 1 in
      args
      @ [ A.movReg 6 buffer; A.dpImm A.opSub 13 13 104; A.movReg buffer 13 ]
      @ call (if stat = 79 then 327 else 197)
      @ [ A.dpImm A.opCmp 0 0 0; A.b ~c:A.ne (label "error") ]
      @ statFromStat64 6
      @ [ A.Label (label "error"); A.dpImm A.opAdd 13 13 104 ]
      @ widenResult @ storeResult
  | 46 ->
      (* ftruncate -> ftruncate64(fd, pad, length low, length high) *)
      [ A.ldr 0 rf 0; A.ldr 2 rf 8; A.ldr 3 rf 12 ]
      @ call 194 @ widenResult @ storeResult
  | 62 ->
      (* lseek -> _llseek(fd, offset high, offset low, &result, whence) *)
      [
        A.ldr 0 rf 0;
        A.ldr 1 rf 12;
        A.ldr 2 rf 8;
        A.dpImm A.opSub 13 13 8;
        A.movReg 3 13;
        A.ldr 4 rf 16;
      ]
      @ call 140
      @ [
          A.dpImm A.opCmp 0 0 0;
          A.b ~c:A.ne (label "error");
          A.ldr 0 13 0;
          A.ldr 1 13 4;
          A.b (label "done");
          A.Label (label "error");
        ]
      @ widenResult
      @ [ A.Label (label "done"); A.dpImm A.opAdd 13 13 8 ]
      @ storeResult
  | (67 | 68) as rw ->
      (* pread64/pwrite64(fd, buf, count, pad, offset low, offset high) *)
      [
        A.ldr 0 rf 0; A.ldr 1 rf 8; A.ldr 2 rf 16; A.ldr 4 rf 24; A.ldr 5 rf 28;
      ]
      @ call (if rw = 67 then 180 else 181)
      @ widenResult @ storeResult
  | 169 ->
      (* gettimeofday: a 64-bit timeval from clock_gettime64(CLOCK_REALTIME) *)
      [ A.dpImm A.opSub 13 13 16; A.movImm 0 0; A.movReg 1 13 ]
      @ call 403
      @ [ A.ldr 4 13 0; A.ldr 5 13 4; A.ldr 6 13 8 ]
      @ A.loadConst 7 1000
      @ [
          A.udiv 6 6 7;
          A.ldr 0 rf 0;
          A.dpImm A.opCmp 0 0 0;
          A.b ~c:A.eq (label "done");
          A.str 4 0 0;
          A.str 5 0 4;
          A.str 6 0 8;
          A.movImm 6 0;
          A.str 6 0 12;
          A.Label (label "done");
          A.dpImm A.opAdd 13 13 16;
        ]
      @ succeed
  | 101 ->
      (* nanosleep -> clock_nanosleep_time64(CLOCK_MONOTONIC, 0, req, rem) *)
      [ A.ldr 2 rf 0; A.ldr 3 rf 8; A.movImm 0 1; A.movImm 1 0 ]
      @ call 407 @ widenResult @ storeResult
  | _ -> (
      match eabiSyscall number with
      | None -> [ A.mvnImm 0 37; A.mvnImm 1 0 ] @ storeResult (* -ENOSYS *)
      | Some eabi ->
          let fix =
            match number with
            | 222 ->
                (* mmap2 takes a page offset; a length past 4 GiB fails, and
                   so does a MAP_STACK past 512 MiB, so the startup stack
                   settles at 256 MiB and an overflow is caught before it
                   takes all the memory. *)
                [
                  A.dpReg A.opMov 5 0 5 ~shift:A.lsr_ ~amount:12;
                  A.ldr 6 rf 12;
                  A.dpImm A.opCmp 0 6 0;
                  A.mvnImm ~c:A.ne 1 0;
                  A.dpImm A.opTst 0 3 0x20000;
                  A.dpImm ~c:A.ne A.opCmp 0 1 0x20000000;
                  A.mvnImm ~c:0x8 1 0;
                ]
            | _ -> []
          in
          args @ fix @ call eabi @ widenResult @ storeResult)

let branchTarget index = "__armv7_w" ^ string_of_int index

(* Translate one instruction; [word] is its ARM64 word index, [x8] the
   constant last moved into X8. *)
(* A compare whose flags only feed the next branch: test the 64-bit operands
   directly instead of saving NZCV. GT/LE/HI/LS swap the operands so the
   SUBS/SBCS pair decides them. *)
let compareAndBranch compare c label =
  let operands =
    match compare with
    | S.CMP_imm (n, imm) ->
        load SpMode n 0 @ A.loadConst 2 imm @ [ A.movImm 3 0 ]
    | S.CMP_reg (n, m) -> load ZeroMode n 0 @ load ZeroMode m 2
    | _ -> Crash.crash "ARMv7: compareAndBranch needs a compare"
  in
  let swapped, c =
    match c with
    | S.GT -> (true, S.LT)
    | S.LE -> (true, S.GE)
    | S.HI -> (true, S.LO)
    | S.LS -> (true, S.HS)
    | other -> (false, other)
  in
  let a, b = if swapped then (2, 0) else (0, 2) in
  let test =
    match c with
    | S.EQ | S.NE -> [ A.dpReg A.opCmp 0 0 2; A.dpReg ~c:A.eq A.opCmp 0 1 3 ]
    | _ -> [ A.dpReg A.opCmp 0 a b; A.dpReg ~s:true A.opSbc 4 (a + 1) (b + 1) ]
  in
  operands @ test @ [ A.b ~c:(condCode c) label ]

(* ARM64 calls leave the return address in X30: add r0, pc, #k points past
   the jump. *)
let callTo jump =
  [
    A.dpImm A.opAdd 0 15 (4 + (4 * List.length jump));
    A.movImm 1 0;
    A.strd 0 rf (slot S.X30);
  ]
  @ jump

let testZero reg = load ZeroMode reg 0 @ [ A.dpReg ~s:true A.opOrr 0 0 1 ]

let testBit reg bit =
  if reg = S.SP then [ A.dpReg A.opCmp 0 0 0 ]
  else
    [
      A.ldr 0 rf (slot reg + if bit >= 32 then 4 else 0);
      A.dpImm A.opTst 0 0 (1 lsl (bit land 31));
    ]

let translate ~data ~word ~x8 instr =
  let dataLabel = function
    | S.CodeLabel name -> A.Code name
    | S.DataLabel ref -> data ref
  in
  let target offset = branchTarget (word + offset) in
  let binary loadOps compute dest =
    load ZeroMode (fst loadOps) 0
    @ load ZeroMode (snd loadOps) 2
    @ compute @ store ZeroMode dest 0
  in
  let perWord op dest n m =
    binary (n, m) [ A.dpReg op 0 0 2; A.dpReg op 1 1 3 ] dest
  in
  match instr with
  | S.Label name -> Ok [ A.Label name ]
  | S.MOVZ (d, imm, sh) ->
      Ok
        (loadConst64 0 (Int64.shift_left (Int64.of_int imm) sh)
        @ store ZeroMode d 0)
  | S.MOVN (d, imm, sh) ->
      Ok
        (loadConst64 0 (Int64.lognot (Int64.shift_left (Int64.of_int imm) sh))
        @ store ZeroMode d 0)
  | S.MOVK (d, imm, sh) ->
      let reg = if sh >= 32 then 1 else 0 in
      let edit =
        if sh = 16 || sh = 48 then [ A.movt reg imm ]
        else
          [
            A.dpReg A.opMov reg 0 reg ~shift:A.lsr_ ~amount:16;
            A.dpReg A.opMov reg 0 reg ~shift:A.lsl_ ~amount:16;
          ]
          @ A.loadConst 2 imm
          @ [ A.dpReg A.opOrr reg reg 2 ]
      in
      Ok (load ZeroMode d 0 @ edit @ store ZeroMode d 0)
  | S.ADD_imm (d, n, imm) ->
      Ok
        (load SpMode n 0
        @ A.addConst ~s:true 0 0 imm scratch
        @ [ A.dpImm A.opAdc 1 1 0 ]
        @ store SpMode d 0)
  | S.SUB_imm (d, n, imm) | S.SUB_imm12 (d, n, imm) ->
      let imm = match instr with S.SUB_imm12 _ -> imm lsl 12 | _ -> imm in
      Ok
        (load SpMode n 0 @ A.loadConst 2 imm
        @ [ A.dpReg ~s:true A.opSub 0 0 2; A.dpImm A.opSbc 1 1 0 ]
        @ store SpMode d 0)
  | S.SUBS_imm (d, n, imm) ->
      Ok
        (load SpMode n 0 @ A.loadConst 2 imm
        @ [ A.movImm 3 0 ]
        @ compare64 @ sub64 @ store ZeroMode d 0)
  | S.CMP_imm (n, imm) ->
      Ok (load SpMode n 0 @ A.loadConst 2 imm @ [ A.movImm 3 0 ] @ compare64)
  | S.CMP_reg (n, m) -> Ok (load ZeroMode n 0 @ load ZeroMode m 2 @ compare64)
  | S.ADD_reg (d, n, m) -> Ok (binary (n, m) add64 d)
  | S.SUB_reg (d, n, m) -> Ok (binary (n, m) sub64 d)
  | S.ADD_shifted (d, n, m, sh) ->
      Ok (binary (n, m) (shiftLeftConst 2 sh @ add64) d)
  | S.SUB_shifted (d, n, m, sh) ->
      Ok (binary (n, m) (shiftLeftConst 2 sh @ sub64) d)
  | S.ADD_extended (d, n, m, ext) ->
      Ok
        (load SpMode n 0 @ load ZeroMode m 2 @ extend ext 2 @ add64
       @ store SpMode d 0)
  | S.SUB_extended (d, n, m, ext) ->
      Ok
        (load SpMode n 0 @ load ZeroMode m 2 @ extend ext 2 @ sub64
       @ store SpMode d 0)
  | S.MUL (d, n, m) ->
      Ok (load ZeroMode n 0 @ load ZeroMode m 2 @ mul64 @ store ZeroMode d 4)
  | S.MADD (d, n, m, a) ->
      Ok
        (load ZeroMode n 0 @ load ZeroMode m 2 @ mul64 @ load ZeroMode a 0
        @ [ A.dpReg ~s:true A.opAdd 0 0 4; A.dpReg A.opAdc 1 1 5 ]
        @ store ZeroMode d 0)
  | S.MSUB (d, n, m, a) ->
      Ok
        (load ZeroMode n 0 @ load ZeroMode m 2 @ mul64 @ load ZeroMode a 0
        @ [ A.dpReg ~s:true A.opSub 0 0 4; A.dpReg A.opSbc 1 1 5 ]
        @ store ZeroMode d 0)
  | S.SDIV (d, n, m) -> Ok (binary (n, m) [ A.bl sdivLabel ] d)
  | S.UDIV (d, n, m) -> Ok (binary (n, m) [ A.bl udivLabel ] d)
  | S.CSET (d, c) ->
      Ok
        ([
           restoreFlags;
           A.movImm 0 0;
           A.movImm ~c:(condCode c) 0 1;
           A.movImm 1 0;
         ]
        @ store ZeroMode d 0)
  | S.CSEL (d, t, f, c) ->
      let other = condCode c lxor 1 in
      Ok
        (load ZeroMode t 0 @ load ZeroMode f 2
        @ [ restoreFlags; A.movReg ~c:other 0 2; A.movReg ~c:other 1 3 ]
        @ store ZeroMode d 0)
  | S.AND_reg (d, n, m) -> Ok (perWord A.opAnd d n m)
  | S.ORR_reg (d, n, m) -> Ok (perWord A.opOrr d n m)
  | S.EOR_reg (d, n, m) -> Ok (perWord A.opEor d n m)
  | S.BIC_reg (d, n, m) -> Ok (perWord A.opBic d n m)
  | S.AND_imm (d, n, mask) ->
      Ok
        (load ZeroMode n 0
        @ andWord 0 (Int64.to_int (Int64.logand mask 0xFFFFFFFFL))
        @ andWord 1 (Int64.to_int (Int64.shift_right_logical mask 32))
        @ store SpMode d 0)
  | S.LSL_reg (d, n, m) ->
      Ok
        (load ZeroMode n 0 @ loadLow ZeroMode m 2
        @ [ A.dpImm A.opAnd 2 2 63 ]
        @ shiftLeft 0 1 2 3 @ store ZeroMode d 0)
  | S.LSR_reg (d, n, m) | S.ASR_reg (d, n, m) ->
      let arithmetic = match instr with S.ASR_reg _ -> true | _ -> false in
      Ok
        (load ZeroMode n 0 @ loadLow ZeroMode m 2
        @ [ A.dpImm A.opAnd 2 2 63 ]
        @ shiftRight ~arithmetic 0 1 2 3
        @ store ZeroMode d 0)
  | S.LSL_imm (d, n, k) ->
      Ok (load ZeroMode n 0 @ shiftLeftConst 0 k @ store ZeroMode d 0)
  | S.LSR_imm (d, n, k) ->
      Ok
        (load ZeroMode n 0
        @ shiftRightConst ~arithmetic:false 0 k
        @ store ZeroMode d 0)
  | S.ASR_imm (d, n, k) ->
      Ok
        (load ZeroMode n 0
        @ shiftRightConst ~arithmetic:true 0 k
        @ store ZeroMode d 0)
  | S.MVN (d, m) ->
      Ok
        (load ZeroMode m 0
        @ [ A.dpReg A.opMvn 0 0 0; A.dpReg A.opMvn 1 0 1 ]
        @ store ZeroMode d 0)
  | S.NEG (d, m) ->
      Ok
        (load ZeroMode m 0
        @ [ A.dpImm ~s:true A.opRsb 0 0 0; A.dpImm A.opRsc 1 1 0 ]
        @ store ZeroMode d 0)
  | S.MOV_reg (d, s) ->
      if s = S.SP then Ok (load SpMode s 0 @ store SpMode d 0)
      else Ok (load ZeroMode s 0 @ store ZeroMode d 0)
  | S.SXTB (d, n) ->
      Ok (load ZeroMode n 0 @ extend ARM64.ExtendSXTB 0 @ store ZeroMode d 0)
  | S.SXTH (d, n) ->
      Ok (load ZeroMode n 0 @ extend ARM64.ExtendSXTH 0 @ store ZeroMode d 0)
  | S.SXTW (d, n) ->
      Ok (load ZeroMode n 0 @ extend ARM64.ExtendSXTW 0 @ store ZeroMode d 0)
  | S.UXTB (d, n) ->
      Ok (load ZeroMode n 0 @ extend ARM64.ExtendUXTB 0 @ store ZeroMode d 0)
  | S.UXTH (d, n) ->
      Ok (load ZeroMode n 0 @ extend ARM64.ExtendUXTH 0 @ store ZeroMode d 0)
  | S.UXTW (d, n) ->
      Ok (load ZeroMode n 0 @ extend ARM64.ExtendUXTW 0 @ store ZeroMode d 0)
  | S.STRB (src, base, offset) ->
      let addr, b, offset = address base offset 4095 in
      Ok (addr @ loadLow ZeroMode src 0 @ [ A.strb 0 b offset ])
  | S.STRB_reg (src, base) ->
      Ok (loadLow SpMode base 4 @ loadLow ZeroMode src 0 @ [ A.strb 0 4 0 ])
  | S.LDRB_imm (d, base, offset) ->
      let addr, b, offset = address base offset 4095 in
      Ok (addr @ [ A.ldrb 0 b offset; A.movImm 1 0 ] @ store ZeroMode d 0)
  | S.LDRB (d, base, index) ->
      Ok
        (loadLow SpMode base 4 @ loadLow ZeroMode index 5
        @ [ A.dpReg A.opAdd 4 4 5; A.ldrb 0 4 0; A.movImm 1 0 ]
        @ store ZeroMode d 0)
  | S.STR (src, base, offset) | S.STUR (src, base, offset) ->
      let addr, b, offset = address base offset 4091 in
      Ok (addr @ load ZeroMode src 0 @ store64To b offset 0)
  | S.LDR (d, base, offset) | S.LDUR (d, base, offset) ->
      let addr, b, offset = address base offset 4091 in
      Ok (addr @ load64From b offset 0 @ store ZeroMode d 0)
  | S.STP (r1, r2, base, offset) ->
      let addr, b, offset = address base offset 4083 in
      Ok
        (addr @ load ZeroMode r1 0 @ load ZeroMode r2 2 @ store64To b offset 0
        @ store64To b (offset + 8) 2)
  | S.LDP (r1, r2, base, offset) ->
      let addr, b, offset = address base offset 4083 in
      Ok
        (addr @ load64From b offset 0
        @ load64From b (offset + 8) 2
        @ store ZeroMode r1 0 @ store ZeroMode r2 2)
  | S.STP_pre (r1, r2, base, offset) ->
      Ok
        (loadLow SpMode base 4
        @ A.addConst 4 4 offset scratch
        @ load ZeroMode r1 0 @ load ZeroMode r2 2 @ store64To 4 0 0
        @ store64To 4 8 2 @ storeLow base 4)
  | S.LDP_post (r1, r2, base, offset) ->
      Ok
        (loadLow SpMode base 4 @ load64From 4 0 0 @ load64From 4 8 2
        @ A.addConst 4 4 offset scratch
        @ storeLow base 4 @ store ZeroMode r1 0 @ store ZeroMode r2 2)
  | S.LDR_fp (d, base, offset) ->
      let addr, b, offset = address base offset 1020 in
      if offset land 3 <> 0 then Error "ARMv7: unaligned VFP offset"
      else Ok (addr @ [ A.vldr (dreg d) b offset ])
  | S.STR_fp (d, base, offset) ->
      let addr, b, offset = address base offset 1020 in
      Ok (addr @ [ A.vstr (dreg d) b offset ])
  | S.LDP_fp (d1, d2, base, offset) ->
      let addr, b, offset = address base offset 1012 in
      Ok (addr @ [ A.vldr (dreg d1) b offset; A.vldr (dreg d2) b (offset + 8) ])
  | S.STP_fp (d1, d2, base, offset) ->
      let addr, b, offset = address base offset 1012 in
      Ok (addr @ [ A.vstr (dreg d1) b offset; A.vstr (dreg d2) b (offset + 8) ])
  | S.BL name -> Ok (callTo [ A.b name ])
  | S.BLR reg -> Ok (loadLow ZeroMode reg 4 @ callTo [ A.bx 4 ])
  | S.BR reg -> Ok (loadLow ZeroMode reg 4 @ [ A.bx 4 ])
  | S.RET -> Ok [ A.ldr 15 rf (slot S.X30) ]
  | S.B_label name -> Ok [ A.b name ]
  | S.B offset -> Ok [ A.b (target offset) ]
  | S.B_cond_label (c, name) -> Ok [ restoreFlags; A.b ~c:(condCode c) name ]
  | S.B_cond (c, offset) ->
      Ok [ restoreFlags; A.b ~c:(condCode c) (target offset) ]
  | S.CBZ (reg, name) -> Ok (testZero reg @ [ A.b ~c:A.eq name ])
  | S.CBNZ (reg, name) -> Ok (testZero reg @ [ A.b ~c:A.ne name ])
  | S.CBZ_offset (reg, offset) ->
      Ok (testZero reg @ [ A.b ~c:A.eq (target offset) ])
  | S.CBNZ_offset (reg, offset) ->
      Ok (testZero reg @ [ A.b ~c:A.ne (target offset) ])
  | S.TBZ (reg, bit, offset) ->
      Ok (testBit reg bit @ [ A.b ~c:A.eq (target offset) ])
  | S.TBNZ (reg, bit, offset) ->
      Ok (testBit reg bit @ [ A.b ~c:A.ne (target offset) ])
  | S.TBZ_label (reg, bit, name) -> Ok (testBit reg bit @ [ A.b ~c:A.eq name ])
  | S.TBNZ_label (reg, bit, name) -> Ok (testBit reg bit @ [ A.b ~c:A.ne name ])
  | S.SVC _ -> (
      match x8 with
      | Some number -> Ok (syscall ~word number)
      | None -> Error "ARMv7: a syscall whose number is not a constant")
  | S.MRS_CNTVCT d -> Ok ([ A.bl clockLabel ] @ store ZeroMode d 0)
  | S.MRS_CNTFRQ d -> Ok (loadConst64 0 1_000_000_000L @ store ZeroMode d 0)
  | S.ADRP (d, label) ->
      Ok
        ([ A.Address (0, dataLabel label, A.Page); A.movImm 1 0 ]
        @ store ZeroMode d 0)
  | S.ADR (d, label) ->
      Ok
        ([ A.Address (0, dataLabel label, A.Full); A.movImm 1 0 ]
        @ store ZeroMode d 0)
  | S.ADD_label (d, n, label) ->
      Ok
        (load SpMode n 0
        @ [ A.Address (2, dataLabel label, A.PageOff) ]
        @ [ A.dpReg ~s:true A.opAdd 0 0 2; A.dpImm A.opAdc 1 1 0 ]
        @ store SpMode d 0)
  | S.FADD (d, n, m) -> Ok [ A.vadd (dreg d) (dreg n) (dreg m) ]
  | S.FSUB (d, n, m) -> Ok [ A.vsub (dreg d) (dreg n) (dreg m) ]
  | S.FMUL (d, n, m) -> Ok [ A.vmul (dreg d) (dreg n) (dreg m) ]
  | S.FDIV (d, n, m) -> Ok [ A.vdiv (dreg d) (dreg n) (dreg m) ]
  | S.FMADD (d, n, m, a) ->
      let d, n, m, a = (dreg d, dreg n, dreg m, dreg a) in
      if d <> n && d <> m then
        Ok ((if d = a then [] else [ A.vmovD d a ]) @ [ A.vfma d n m ])
      else
        let t =
          List.find (fun r -> r <> n && r <> m && r <> a) [ 0; 1; 2; 3 ]
        in
        Ok [ A.vpushD t; A.vmovD t a; A.vfma t n m; A.vmovD d t; A.vpopD t ]
  | S.FNEG (d, n) -> Ok [ A.vneg (dreg d) (dreg n) ]
  | S.FABS (d, n) -> Ok [ A.vabs (dreg d) (dreg n) ]
  | S.FSQRT (d, n) -> Ok [ A.vsqrt (dreg d) (dreg n) ]
  | S.FCMP (n, m) ->
      Ok [ A.vcmp (dreg n) (dreg m); A.vmrsApsr; A.mrsApsr flags ]
  | S.FMOV_reg (d, n) -> Ok [ A.vmovD (dreg d) (dreg n) ]
  | S.FMOV_imm (d, value) ->
      Ok (loadConst64 0 (Int64.bits_of_float value) @ [ A.vmovToD (dreg d) 0 1 ])
  | S.FMOV_zero d -> Ok [ A.movImm 0 0; A.movImm 1 0; A.vmovToD (dreg d) 0 1 ]
  | S.FMOV_to_gp (d, n) -> Ok ([ A.vmovFromD 0 1 (dreg n) ] @ store ZeroMode d 0)
  | S.FMOV_from_gp (d, n) -> Ok (load ZeroMode n 0 @ [ A.vmovToD (dreg d) 0 1 ])
  | S.SCVTF (d, n) ->
      Ok (load ZeroMode n 0 @ [ A.bl intToFloatLabel; A.vmovToD (dreg d) 0 1 ])
  | S.FCVTZS (d, n) ->
      Ok
        ([ A.vmovFromD 0 1 (dreg n); A.bl floatToIntLabel ] @ store ZeroMode d 0)
  | S.CNT_8B (d, n) -> Ok [ A.vcnt8 (dreg d) (dreg n) ]
  | S.ADDV_8B (d, n) ->
      Ok
        [
          A.vpaddlU 0 (dreg d) (dreg n);
          A.vpaddlU 1 (dreg d) (dreg d);
          A.vpaddlU 2 (dreg d) (dreg d);
        ]
  | S.UMOV_byte (d, n) ->
      Ok
        ([ A.vmovFromD 0 1 (dreg n); A.uxtb 0 0; A.movImm 1 0 ]
        @ store ZeroMode d 0)
