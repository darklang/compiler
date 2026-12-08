# ARMv7 Backend

`--target=linux-armv7` produces a static 32-bit ARM Linux executable (ELF32,
EABI5, hard-float) for ARMv7-A cores with VFPv4, NEON and integer divide, such
as the Cortex-A7 in the reMarkable 2.

The target reuses the ARM64 code generator. `Platform.LinuxARMv7` is an ARM64
target with Linux syscalls, so LIR, register allocation, ARM64 code generation
and the whole runtime are shared. `src/backend/armv7/` then lowers the final
symbolic ARM64 instructions to A32:

- **Registers.** X0–X30 live in eight-byte slots of a register file in .bss,
  low word first, and SP stays in r9. Each ARM64 instruction loads its operands into A32
  register pairs, computes the 64-bit result and stores it back, so every value
  keeps its ARM64 width and heap layouts do not change; pointers use the low
  word. r11 holds the register file and r10 the NZCV flags of the last compare.
  D0–D31 map directly to VFP D0–D31.
- **Flags.** A 64-bit compare runs `SUBS`/`SBCS` and saves N, C and V, with Z
  taken from both result words. Conditional branches, `CSEL` and `CSET` restore
  the saved flags. `FCMP` saves the VFP flags, which use the same encoding.
  A compare that only feeds the next conditional branch branches directly.
- **Calls.** `BL`/`BLR` store the A32 return address in X30's slot and `RET`
  loads it, so frames, closures and tail calls work as on ARM64.
- **Helpers.** 64-bit division, `SCVTF`, `FCVTZS` (truncating and saturating,
  NaN gives 0) and the cycle counter (CLOCK_MONOTONIC in nanoseconds) are
  small A32 routines in every executable.
- **Syscalls.** Each `SVC` follows a constant move into X8; the translator
  renumbers Linux arm64 calls to EABI ones, using the 64-bit-time variants
  (`clock_gettime64`, `ppoll_time64`, …) and `mmap2`. Results are
  sign-extended only in the errno range, so mappings above 2 GiB stay
  positive. Pointer arrays (`execve`) and timevals
  (`SO_RCVTIMEO`) are narrowed to their 32-bit layouts. `rt_sigaction` passes
  `SIG_DFL`/`SIG_IGN` through and skips the overflow handler, so a stack
  overflow ends with SIGSEGV rather than the overflow message.
- **Startup.** `__armv7_start` copies the kernel's argc/argv/envp block into the
  ARM64 eight-byte layout below the original stack and enters the program.

The file is one R+X segment (code, float pool, string pool) and one R+W
segment for the register file and leak counter on separate 64 KiB-aligned
pages. Unloaded `.symtab`/`.strtab` sections name every code label.

The 32-bit address space limits reservations: the stack takes 2 GiB and the
heap falls back to 512 MiB.

## Validation

`./run-tests --target=linux-armv7` runs the E2E suite through
`/opt/dcb/qemu/qemu-arm`. The benchmark programs build and match their
expected output under QEMU and on a reMarkable 2.
