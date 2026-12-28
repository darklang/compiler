#!/usr/bin/env python3
"""Compiled programs that keep freeing values of changing sizes run in flat memory:
four times the rounds must not need more memory than one."""
import os
import pathlib
import subprocess
import sys
import tempfile
import darkc_cache

PROGRAMS = {
    "shrinking string": ('''let row (i: Int64) : String = Stdlib.Int64.toString(i) + ",row " + Stdlib.Int64.toString(i) + ",x"
let rows (n: Int64) (acc: List<String>) : List<String> =
  if n == 0L then acc else rows((n - 1L), (Stdlib.List.push(acc, (row(n)))))
let shrink (text: String) : Int64 =
  Stdlib.String.byteLength (Stdlib.List.fold((Stdlib.List.range(1L, 1000L)), text, (fun acc _ ->
    Stdlib.String.byteSlice(acc, 17L, (Stdlib.String.byteLength(acc))))))
let text = Stdlib.String.join((rows(4000L, [])), "\\n") in
Stdlib.List.fold((Stdlib.List.range(1L, ROUNDS)), 0L, (fun total _ -> total + shrink(text)))
''', lambda rounds: rounds * (len("\n".join(f"{i},row {i},x" for i in range(1, 4001))) - 1000 * 17)),
    "strings and blobs of many sizes": ('''let filler (piece: String) (n: Int64) : String =
  Stdlib.String.join((Stdlib.List.map((Stdlib.List.range(1L, n)), (fun _ -> piece))), "")
let size (i: Int64) : Int64 = 5000L + (i * 7919L) % 60000L
Stdlib.List.fold((Stdlib.List.range(1L, (ROUNDS * 100L))), 0L, (fun total i ->
  let text = filler("xy", (size(i))) in
  total + Stdlib.Bytes.length (Stdlib.Blob.fromString (text + "z"))))
''', lambda rounds: sum(2 * (5000 + (i * 7919) % 60000) + 1 for i in range(1, rounds * 100 + 1))),
    "dicts, lists and closures": ('''let filler (piece: String) (n: Int64) : String =
  Stdlib.String.join((Stdlib.List.map((Stdlib.List.range(1L, n)), (fun _ -> piece))), "")
let round (r: Int64) : Int64 =
  let big = filler("q", (10000L + r * 13L)) in
  let d = Stdlib.List.fold((Stdlib.List.range(1L, 2000L)), Stdlib.Dict.empty, (fun acc i ->
    Stdlib.Dict.set(acc, (Stdlib.Int64.toString(i)), (filler("v", (i % 300L)))))) in
  let xs = Stdlib.List.map((Stdlib.List.range(1L, 20000L)), (fun x -> Stdlib.String.byteLength(big) + x)) in
  Stdlib.Dict.size(d) + Stdlib.List.length (Stdlib.List.filter(xs, (fun x -> x % 2L == 0L)))
Stdlib.List.fold((Stdlib.List.range(1L, (ROUNDS * 4L))), 0L, (fun total r -> total + round(r)))
''', lambda rounds: rounds * 4 * 12000),
}


def run(binary, output):
    """Exit status, stdout and stderr, and the program's own peak RSS in KB."""
    with open(output, "wb") as out:
        process = subprocess.Popen([str(binary)], stdout=out, stderr=subprocess.STDOUT)
        _, status, usage = os.wait4(process.pid, 0)
    return os.waitstatus_to_exitcode(status), pathlib.Path(output).read_bytes(), usage.ru_maxrss


def main():
    compiler = str(pathlib.Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="dark-reclaim-") as directory:
        root = pathlib.Path(directory)
        cache = darkc_cache.flags(compiler, root)
        for name, (template, expected) in PROGRAMS.items():
            peaks = []
            for rounds in [5, 20]:
                source = root / "program.dark"
                binary = root / f"program-{rounds}"
                source.write_text(template.replace("ROUNDS", f"{rounds}L"), encoding="utf-8")
                subprocess.run([compiler, *cache, "-q", "--emit-result", str(source), "-o", str(binary)],
                               check=True, timeout=600)
                code, output, peak = run(binary, root / "output")
                assert (code, output) == (0, f"{expected(rounds)}\n".encode()), (name, rounds, code, output)
                peaks.append(peak)
            assert peaks[1] <= peaks[0] + 16 * 1024, (name, peaks)
    print("Programs freeing values of changing sizes run in flat memory")


if __name__ == "__main__":
    main()
