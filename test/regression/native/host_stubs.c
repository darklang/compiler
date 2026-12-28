/* Host-only test facilities absent from OCaml Unix: pseudo-terminals,
   window size changes, SIGWINCH, and the peak RSS of one child. */
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/memory.h>
#include <caml/unixsupport.h>
#include <errno.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>
#endif

CAMLprim value dark_test_openpty(value unit) {
  CAMLparam1(unit);
  CAMLlocal1(pair);
  int master, slave;
  if (openpty(&master, &slave, NULL, NULL, NULL) < 0)
    caml_uerror("openpty", Nothing);
  pair = caml_alloc_small(2, 0);
  Field(pair, 0) = Val_int(master);
  Field(pair, 1) = Val_int(slave);
  CAMLreturn(pair);
}

CAMLprim value dark_test_set_size(value fd, value cols, value rows) {
  struct winsize size = { .ws_row = Int_val(rows), .ws_col = Int_val(cols) };
  if (ioctl(Int_val(fd), TIOCSWINSZ, &size) < 0)
    caml_uerror("TIOCSWINSZ", Nothing);
  return Val_unit;
}

CAMLprim value dark_test_resize(value pid) {
  if (kill(Int_val(pid), SIGWINCH) < 0)
    caml_uerror("SIGWINCH", Nothing);
  return Val_unit;
}

CAMLprim value dark_test_peak_kib(value pid) {
  int status;
  struct rusage usage;
  pid_t result;
  do {
    result = wait4(Int_val(pid), &status, WNOHANG, &usage);
  } while (result < 0 && errno == EINTR);
  if (result < 0) caml_uerror("wait4", Nothing);
  if (result == 0) return Val_none;
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
    caml_failwith("Memory workload failed");
#ifdef __APPLE__
  return caml_alloc_some(Val_long(usage.ru_maxrss / 1024));
#else
  return caml_alloc_some(Val_long(usage.ru_maxrss));
#endif
}
