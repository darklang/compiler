#!/usr/bin/env python3
"""A whole program whose ownership variants and closure specializations are made in one compile."""
from pathlib import Path
import subprocess
import sys
import tempfile
import darkc_cache

# digits gets an ownership variant numbered past the symbols; the nested iter's
# known-closure helper used to take the same id, so main called the wrong function
PROGRAM = """let digits(n: Int64): List<Int64> = Stdlib.List.map(Stdlib.List.range(0, 53), fun i -> i / n)

let nestedReads(n: Int64): Int64 =
  let s = digits(n)
  [ [ 1, 2 ], [ 3 ] ] |> Stdlib.List.iter(fun runs -> runs |> Stdlib.List.iter(fun run -> Stdlib.printLine(Stdlib.Int64.toString(Stdlib.List.getAt(s, 30) |> Stdlib.Option.withDefault(-5)))))
  0

nestedReads(9)
"""


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="dark-function-ids-") as temporary:
        directory = Path(temporary)
        source = directory / "program.dark"
        source.write_text(PROGRAM, encoding="utf-8")
        output = directory / "program"
        subprocess.run([str(compiler), *darkc_cache.flags(compiler), "-q", str(source), "-o", str(output)],
                       check=True, timeout=300)
        result = subprocess.run([str(output)], capture_output=True, text=True, timeout=10, check=False)
        assert (result.returncode, result.stdout) == (0, "3\n3\n3\n"), (result.returncode, result.stdout, result.stderr)
    print("Ownership variants and closure specializations keep distinct function ids")


if __name__ == "__main__":
    main()
