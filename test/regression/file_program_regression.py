#!/usr/bin/env python3
"""A program file compiles what the same code as an expression compiles: stdlib fns it
reaches bring the values and equality helpers they need."""
from pathlib import Path
import subprocess
import sys
import tempfile
import darkc_cache

PROGRAMS = [
    # Dict.isEmpty compares with Dict.empty, a value nothing else here names.
    ('Stdlib.printLine(Stdlib.Bool.toString(Stdlib.Dict.isEmpty(Stdlib.Dict.singleton("a", 1L))))\n',
     "false"),
    # ...and at a dict of the program's own type it needs that type's equality.
    ("type Shape =\n  | Dot\n  | Line of Int64\n\n"
     "let isEmpty(d: Dict<String, Shape>): Bool = Stdlib.Dict.isEmpty(d)\n\n"
     'Stdlib.printLine(Stdlib.Bool.toString(isEmpty(Stdlib.Dict.singleton("a", Shape.Dot))))\n',
     "false"),
]


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="file-program-") as temporary:
        cache = darkc_cache.flags(compiler, temporary)
        source = Path(temporary) / "program.dark"
        program = Path(temporary) / "program"
        for text, expected in PROGRAMS:
            source.write_text(text, encoding="utf-8")
            result = subprocess.run([compiler, *cache, "-q", str(source), "-o", str(program)],
                                    capture_output=True, text=True, timeout=300)
            assert result.returncode == 0, text + result.stdout + result.stderr
            output = subprocess.check_output([str(program)], text=True, timeout=10).strip()
            assert output == expected, text + output
    print("Program files reach the values and equality helpers their stdlib calls need")


if __name__ == "__main__":
    main()
